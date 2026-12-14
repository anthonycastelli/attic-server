import AtticAPI
import Fluent
import Foundation

extension Store {
    // MARK: - Index

    /// Every live item the user can see, in ID order, a page at a time: what the Mac and
    /// iPhone hand to Spotlight. Their own top folder is left out; the apps have it as root.
    func index(for userID: UUID, after cursor: UUID?, limit: Int) async throws -> ChildrenPage {
        let spaces = try await self.accessibleSpaces(for: userID)
        let personalRoot = spaces.first { $0.kind == .personal && $0.isOwner }?.rootItemID
        var query = ItemRecord.query(on: self.database)
            .filter(\.$spaceID ~~ spaces.map(\.spaceID))
            .filter(\.$deletedAt == nil)
            .sort(\.$id)
            .limit(limit + 1)
        if let cursor { query = query.filter(\.$id > cursor) }
        var records = try await query.all()
        var next: String?
        if records.count > limit {
            records.removeLast()
            next = records.last?.id?.uuidString
        }
        let items = try await self.dtos(records.filter { $0.id != personalRoot }, for: userID)
        return ChildrenPage(items: items, nextCursor: next)
    }

    // MARK: - Space report

    static let reportLength = 25

    /// Where the user's space went: everything in the spaces they own, as their quota counts it.
    func spaceReport(for userID: UUID) async throws -> SpaceReport {
        let db = self.database
        guard let user = try await UserRecord.find(userID, on: db) else { throw AtticError.notFound("User") }
        let owned = try await SpaceRecord.query(on: db).filter(\.$owner.$id == userID).all()
        let spaceIDs = owned.compactMap(\.id)
        let personalRoot = owned.first { $0.kind == .personal }?.rootItemID
        let records = spaceIDs.isEmpty ? [] : try await ItemRecord.query(on: db).filter(\.$spaceID ~~ spaceIDs).all()
        let versions = spaceIDs.isEmpty ? 0 : try await VersionRecord.query(on: db).filter(\.$spaceID ~~ spaceIDs).sum(\.$size) ?? 0

        let files = records.filter { $0.kind == .file && !$0.isDeleted }
        let trash = records.filter { $0.kind == .file && $0.isDeleted }.reduce(0) { $0 + $1.size }

        var totals: [StorageCategory.Kind: (bytes: Int64, count: Int)] = [:]
        for file in files {
            let kind = StorageCategory.kind(of: file.name)
            totals[kind, default: (0, 0)].bytes += file.size
            totals[kind, default: (0, 0)].count += 1
        }
        let categories = totals.map { StorageCategory(kind: $0.key, bytes: $0.value.bytes, count: $0.value.count) }
            .filter { $0.bytes > 0 }
            .sorted { $0.bytes > $1.bytes }

        // Hidden files (.DS_Store and the like) aren't worth showing anyone.
        let visible = files.filter { !$0.name.hasPrefix(".") && $0.size > 0 }
        let largest = Array(visible.sorted { $0.size > $1.size }.prefix(Self.reportLength))
        let yearAgo = Date().addingTimeInterval(-365 * 86400)
        let oldVideos = Array(visible
            .filter { StorageCategory.kind(of: $0.name) == .videos && $0.modifiedAt < yearAgo }
            .sorted { $0.size > $1.size }
            .prefix(Self.reportLength))
        let hashed = visible.filter { $0.contentHash != nil }
        var copies: [[ItemRecord]] = []
        for group in Dictionary(grouping: hashed, by: { $0.contentHash ?? "" }).values where group.count > 1 {
            copies.append(group.sorted { $0.createdAt < $1.createdAt })
        }
        func extra(_ group: [ItemRecord]) -> Int64 { group[0].size * Int64(group.count - 1) }
        copies.sort { extra($0) > extra($1) }
        let groups = Array(copies.prefix(Self.reportLength))

        // One DTO pass for everything shown, and the folders above each.
        var shown: [ItemRecord] = largest
        shown += oldVideos
        for group in groups { shown += group }
        let dtos = try await Dictionary(self.dtos(shown, for: userID).map { ($0.id, $0) }) { first, _ in first }
        let folders = Dictionary(uniqueKeysWithValues: records.filter { $0.kind == .folder }.compactMap { record in
            record.id.map { ($0, record) }
        })
        func file(_ record: ItemRecord) -> StorageFile? {
            guard let id = record.id, let dto = dtos[id] else { return nil }
            var names: [String] = []
            var parent = record.parentID
            // Up to the top of Attic. A shared folder's own top counts, by its name.
            while let id = parent, id != personalRoot, let folder = folders[id] {
                names.insert(folder.name, at: 0)
                parent = folder.parentID
            }
            return StorageFile(item: dto, folder: names.joined(separator: "/"))
        }

        return SpaceReport(
            usedBytes: user.usedBytes,
            quotaBytes: user.quotaBytes,
            categories: categories,
            versionsBytes: versions,
            trashBytes: trash,
            largest: largest.compactMap(file),
            duplicates: groups.map { DuplicateGroup(files: $0.compactMap(file)) }.filter { $0.files.count > 1 },
            oldVideos: oldVideos.compactMap(file),
        )
    }
}

extension Store {
    /// A folder and everything in it as zip entries, under the folder's own name. Hidden
    /// files (.DS_Store and the like) are left out.
    func zipEntries(of folder: ItemRecord, named name: String) async throws -> [ZipStream.Entry] {
        let base = try await self.path(of: folder)
        let top = name.replacingOccurrences(of: "/", with: "-")
        var entries = [ZipStream.Entry(path: top + "/", file: nil, size: 0, modified: folder.modifiedAt)]
        // Level by level: each folder's archive path, keyed by its ID.
        var level: [UUID: String] = try [folder.requireID(): top]
        while !level.isEmpty {
            let children = try await ItemRecord.query(on: self.database)
                .filter(\.$parentID ~~ Array(level.keys))
                .filter(\.$deletedAt == nil)
                .sort(\.$name)
                .all()
            var next: [UUID: String] = [:]
            for child in children where !child.name.hasPrefix(".") && child.kind != .symlink {
                guard let id = child.id, let parent = child.parentID, let parentPath = level[parent] else { continue }
                let path = parentPath + "/" + child.name
                let disk = base + path.dropFirst(top.count)
                if child.kind == .folder {
                    entries.append(ZipStream.Entry(path: path + "/", file: nil, size: 0, modified: child.modifiedAt))
                    next[id] = path
                } else {
                    entries.append(ZipStream.Entry(path: path, file: disk, size: child.size, modified: child.modifiedAt))
                }
            }
            level = next
        }
        return entries
    }
}
