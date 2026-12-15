import AtticAPI
import FluentKit
import Foundation
import SQLKit

/// Checks that every file and folder the index knows is where the index says, with its
/// ID in the `user.attic.id` attribute. After a move, `repair` writes back IDs the copy
/// dropped (many copy tools leave extended attributes behind), before the reconciler sees
/// the files: otherwise it would take them for new files and drop the old rows, and with
/// them share links, version history and what the devices have synced.
struct FileIdentityCheck {
    struct Report: Codable, Equatable, Sendable {
        var checked = 0
        /// On disk with the right ID already.
        var matched = 0
        /// On disk without an ID (or, before repair, would need one written).
        var stamped = 0
        /// On disk with the right ID, but a different modification time: the copy didn't
        /// keep it. The index takes the new time so the apps don't download it again.
        var retimed = 0
        /// Carries a different item's ID: left alone, and the reconciler sorts it out.
        var conflicts = 0
        var missing = 0
        var unwritable = 0
        var missingExamples: [String] = []
        var spaces = 0
        var missingSpaces: [String] = []
        var versionsChecked = 0
        var versionsMissing = 0

        var found: Int { self.matched + self.stamped + self.conflicts }
        var isClean: Bool { self.missing == 0 && self.missingSpaces.isEmpty && self.unwritable == 0 }
    }

    struct Space {
        var id: UUID
        var path: String
        var rootID: UUID?
    }

    struct Node {
        var id: UUID
        var spaceID: UUID
        var parentID: UUID?
        var name: String
        var kind: ItemKind
        var size: Int64
        var fsMtime: Double
    }

    let config: AtticConfig
    /// Where the index is read from: the running server's, or a restored one not yet open.
    let db: any SQLDatabase
    /// Where a repair writes: the running server's database. A check needs none.
    var writer: (any Database)?

    /// Walks the index and the disk. With `repair`, writes missing IDs and updates the
    /// index's modification times and inodes; without it, only looks.
    func run(repair: Bool, progress: ((Int) -> Void)? = nil) async throws -> Report {
        var report = Report()
        let spaces = try await self.loadSpaces()
        report.spaces = spaces.count
        let nodes = try await self.loadLiveItems()
        var byID: [UUID: Node] = [:]
        byID.reserveCapacity(nodes.count)
        for node in nodes { byID[node.id] = node }
        let spaceByID = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        for space in spaces where !DiskIO.isDirectory(space.path) {
            report.missingSpaces.append(self.display(space.path))
        }

        var paths: [UUID: String] = [:]
        func path(of id: UUID, depth: Int = 0) -> String? {
            if let known = paths[id] { return known }
            guard depth < 512, let node = byID[id] else { return nil }
            let result: String?
            if let parentID = node.parentID {
                result = path(of: parentID, depth: depth + 1).map { $0 + "/" + node.name }
            } else {
                result = spaceByID[node.spaceID]?.path
            }
            paths[id] = result
            return result
        }

        var updates: [(id: UUID, inode: Int64, mtime: Double?)] = []
        for node in nodes {
            report.checked += 1
            if report.checked % 10000 == 0 { progress?(report.checked) }
            guard let path = path(of: node.id), let stat = DiskIO.stat(path),
                  stat.isDirectory == (node.kind == .folder), stat.isSymlink == (node.kind == .symlink)
            else {
                report.missing += 1
                if report.missingExamples.count < 20 {
                    report.missingExamples.append(path(of: node.id).map(self.display) ?? node.name)
                }
                continue
            }
            // Symlinks can't carry the attribute everywhere; their path is their identity.
            let current = node.kind == .symlink ? node.id : DiskIO.readID(path)
            var retime: Double?
            if node.kind == .file, stat.size == node.size, stat.mtime != node.fsMtime {
                retime = stat.mtime
            }
            switch current {
            case node.id:
                report.matched += 1
            case nil:
                if repair, !DiskIO.writeID(node.id, to: path) {
                    report.unwritable += 1
                    continue
                }
                if !repair, access(path, W_OK) != 0 {
                    report.unwritable += 1
                    continue
                }
                report.stamped += 1
            default:
                report.conflicts += 1
                continue
            }
            if retime != nil { report.retimed += 1 }
            if repair { updates.append((node.id, stat.inode, retime)) }
        }
        if repair, let writer {
            try await self.apply(updates, on: writer)
        }
        try await self.checkVersions(into: &report)
        return report
    }

    private func apply(_ updates: [(id: UUID, inode: Int64, mtime: Double?)], on writer: any Database) async throws {
        let rows = updates.map { Update(id: $0.id, inode: $0.inode, mtime: $0.mtime) }
        for start in stride(from: 0, to: rows.count, by: 500) {
            let batch = Array(rows[start ..< min(start + 500, rows.count)])
            try await writer.writeTransaction { tx in
                guard let sql = tx as? any SQLDatabase else { return }
                for update in batch {
                    if let mtime = update.mtime {
                        try await sql.raw("UPDATE items SET inode = \(bind: update.inode), fs_mtime = \(bind: mtime) WHERE id = \(bind: update.id)").run()
                    } else {
                        try await sql.raw("UPDATE items SET inode = \(bind: update.inode) WHERE id = \(bind: update.id)").run()
                    }
                }
            }
        }
    }

    private struct Update: Sendable {
        var id: UUID
        var inode: Int64
        var mtime: Double?
    }

    private func checkVersions(into report: inout Report) async throws {
        let rows = try await self.db.raw("SELECT item_id, content_version FROM versions").all()
        for row in rows {
            let itemID = try row.decode(column: "item_id", as: UUID.self)
            let version = try row.decode(column: "content_version", as: Int64.self)
            report.versionsChecked += 1
            if !DiskIO.exists(self.config.versionsPath + "/" + itemID.uuidString + "/\(version)") {
                report.versionsMissing += 1
            }
        }
    }

    private func loadSpaces() async throws -> [Space] {
        try await self.db.raw("SELECT id, kind, disk_name, root_item_id FROM spaces").all().map { row in
            let kind = try row.decode(column: "kind", as: String.self)
            let disk = try row.decode(column: "disk_name", as: String.self)
            let base = kind == SpaceKind.shared.rawValue ? self.config.sharedPath : self.config.usersPath
            return try Space(
                id: row.decode(column: "id", as: UUID.self),
                path: base + "/" + disk,
                rootID: row.decode(column: "root_item_id", as: UUID?.self),
            )
        }
    }

    private func loadLiveItems() async throws -> [Node] {
        try await self.db.raw("SELECT id, space_id, parent_id, name, kind, size, fs_mtime FROM items WHERE deleted_at IS NULL").all().map { row in
            try Node(
                id: row.decode(column: "id", as: UUID.self),
                spaceID: row.decode(column: "space_id", as: UUID.self),
                parentID: row.decode(column: "parent_id", as: UUID?.self),
                name: row.decode(column: "name", as: String.self),
                kind: ItemKind(rawValue: row.decode(column: "kind", as: String.self)) ?? .file,
                size: row.decode(column: "size", as: Int64.self),
                fsMtime: row.decode(column: "fs_mtime", as: Double.self),
            )
        }
    }

    func display(_ path: String) -> String { self.config.displayPath(path) }
}

extension AtticConfig {
    /// The path as the NAS shows it, when the compose file said where the data folder is.
    func displayPath(_ path: String) -> String {
        guard let host = self.dataHostPath, path.hasPrefix(self.dataPath) else { return path }
        return host + path.dropFirst(self.dataPath.count)
    }
}

extension DiskIO {
    static func isDirectory(_ path: String) -> Bool {
        self.stat(path)?.isDirectory == true
    }
}
