import AtticAPI
import Fluent
import Foundation

/// Who is making a change, for conflict names and the audit log.
struct Actor: Sendable {
    var userID: UUID
    var deviceName: String
    /// Set for files someone sent through a file request: the link and the name they gave.
    var fileRequest: FileRequestSender?
}

struct FileRequestSender: Sendable {
    var linkID: UUID
    var name: String
}

extension Store {
    // MARK: - Create

    func createFolder(name: String, in parentID: UUID, by actor: Actor) async throws -> ItemRecord {
        guard ItemName.isValid(name), !ItemName.isIgnored(name) else {
            throw AtticError(.invalidName, "“\(name)” can't be used as a name.")
        }
        let result = try await self.exclusive {
            try await self.database.writeTransaction { db in
                let (parent, access) = try await self.item(parentID, for: actor.userID, on: db)
                guard parent.kind == .folder else { throw AtticError(.badRequest, "The parent isn't a folder.") }
                guard access.canWrite else { throw AtticError.forbidden }
                if let existing = try await self.liveChild(named: name, in: parentID, on: db) {
                    throw try await AtticError(
                        .nameTaken,
                        "An item named “\(name)” already exists.",
                        item: self.dto(existing, for: actor.userID, on: db),
                    )
                }
                let path = try await self.path(of: parent, on: db) + "/" + name
                // On disk but not in the index yet: made over SMB a moment ago.
                guard !DiskIO.exists(path) else { throw AtticError(.nameTaken, "An item named “\(name)” already exists.") }
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
                return try await self.indexNewItem(at: path, spaceID: parent.spaceID, parentID: parentID, name: name, on: db)
            }
        }
        await self.didCommitChanges()
        return result
    }

    // MARK: - Rename and move

    func update(_ itemID: UUID, name newName: String?, parentID newParentID: UUID?, baseMetadataVersion: Int64?, by actor: Actor)
        async throws -> ItemRecord
    {
        if let newName {
            guard ItemName.isValid(newName), !ItemName.isIgnored(newName) else {
                throw AtticError(.invalidName, "“\(newName)” can't be used as a name.")
            }
        }
        let result = try await self.exclusive {
            let result = try await self.database.writeTransaction { db -> (ItemRecord, [UUID]) in
                let (item, access) = try await self.item(itemID, for: actor.userID, on: db)
                if let base = baseMetadataVersion, base != item.metadataVersion {
                    throw try await AtticError(
                        .versionConflict,
                        "The item changed on the server.",
                        item: self.dto(item, for: actor.userID, on: db),
                    )
                }
                guard access.canWrite else { throw AtticError.forbidden }
                let isSpaceRoot = item.parentID == nil
                let name = newName ?? item.name
                var targetParentID = newParentID ?? item.parentID
                // A shared root reports the caller's root as its parent; "moving" it there is a no-op.
                if isSpaceRoot {
                    guard access.kind == .shared, access.isOwner else { throw AtticError.forbidden }
                    targetParentID = nil
                }
                if name == item.name, targetParentID == item.parentID { return (item, []) }

                if isSpaceRoot {
                    // Renaming a shared folder renames it for every member.
                    return try await (self.renameSharedRoot(item, to: name, on: db), [])
                }

                guard let targetParentID else { throw AtticError(.badRequest, "A destination is required.") }
                let (target, targetAccess) = try await self.item(targetParentID, for: actor.userID, on: db)
                guard target.kind == .folder else { throw AtticError(.badRequest, "The destination isn't a folder.") }
                guard targetAccess.canWrite else { throw AtticError.forbidden }
                if item.kind == .folder, try await self.isDescendant(target, of: item, on: db) {
                    throw AtticError(.badRequest, "A folder can't be moved inside itself.")
                }
                if let existing = try await self.liveChild(named: name, in: targetParentID, on: db), existing.id != item.id {
                    throw try await AtticError(
                        .nameTaken,
                        "An item named “\(name)” already exists there.",
                        item: self.dto(existing, for: actor.userID, on: db),
                    )
                }

                let from = try await self.path(of: item, on: db)
                let to = try await self.path(of: target, on: db) + "/" + name
                let movesSpace = target.spaceID != item.spaceID
                var subtree: [ItemRecord] = []
                if movesSpace {
                    subtree = try await self.subtree(of: item, on: db)
                    let bytes = subtree.filter { $0.kind == .file }.reduce(Int64(0)) { $0 + $1.size }
                    try await self.checkRoom(forAdditional: bytes, ownerID: targetAccess.ownerID, on: db)
                }
                try DiskIO.moveToFreeName(from, to)

                item.name = name
                item.parentID = targetParentID
                item.metadataVersion += 1
                try await item.update(on: db)
                try await self.recordChange(item, .upsert, on: db)

                var owners: [UUID] = []
                if movesSpace {
                    let oldSpace = item.spaceID
                    for node in subtree {
                        // Members of the old space see the subtree go; the new space's see it arrive.
                        try await ChangeRecord(spaceID: oldSpace, itemID: node.requireID(), op: .delete).create(on: db)
                        node.spaceID = target.spaceID
                        if node.id == item.id { node.metadataVersion = item.metadataVersion }
                        try await node.save(on: db)
                        try await self.recordChange(node, .upsert, on: db)
                    }
                    try await VersionRecord.query(on: db)
                        .filter(\.$itemID ~~ subtree.compactMap(\.id))
                        .set(\.$spaceID, to: target.spaceID)
                        .update()
                    owners = [access.ownerID, targetAccess.ownerID]
                }
                for owner in Set(owners) {
                    try await self.recomputeUsage(ownerID: owner, on: db)
                }
                return (item, owners)
            }
            return result.0
        }
        await self.didCommitChanges()
        return result
    }

    private func renameSharedRoot(_ item: ItemRecord, to name: String, on db: any Database) async throws -> ItemRecord {
        guard let space = try await SpaceRecord.find(item.spaceID, on: db) else { throw AtticError.notFound() }
        if try await SpaceRecord.query(on: db).filter(\.$kind == .shared).filter(\.$diskName == name).first() != nil {
            throw AtticError(.nameTaken, "A shared folder named “\(name)” already exists.")
        }
        try DiskIO.moveToFreeName(self.config.sharedPath + "/" + space.diskName, self.config.sharedPath + "/" + name)
        space.diskName = name
        try await space.update(on: db)
        item.name = name
        item.metadataVersion += 1
        try await item.update(on: db)
        try await self.recordChange(item, .upsert, on: db)
        return item
    }

    func isDescendant(_ candidate: ItemRecord, of ancestor: ItemRecord, on db: any Database) async throws -> Bool {
        let ancestorID = try ancestor.requireID()
        var current: ItemRecord? = candidate
        while let node = current {
            if node.id == ancestorID { return true }
            guard let parentID = node.parentID else { return false }
            current = try await ItemRecord.find(parentID, on: db)
        }
        return false
    }

    // MARK: - Trash

    /// Moves an item to the trash: never permanent. A folder takes its contents with it.
    func trash(_ itemID: UUID, baseVersion: Int64? = nil, by actor: Actor) async throws {
        try await self.exclusive {
            try await self.database.writeTransaction { db in
                let (item, access) = try await self.item(itemID, for: actor.userID, on: db)
                guard item.parentID != nil else {
                    throw AtticError(.forbidden, "A space's top folder can't be deleted.")
                }
                guard access.canWrite else { throw AtticError.forbidden }
                if let baseVersion, baseVersion != item.contentVersion, item.kind == .file {
                    throw try await AtticError(
                        .versionConflict,
                        "The file changed on the server.",
                        item: self.dto(item, for: actor.userID, on: db),
                    )
                }
                try await self.moveToTrash(item, on: db)
            }
        }
        await self.didCommitChanges()
    }

    /// Moves the subtree on disk to `.attic/trash/<id>` and marks every row deleted.
    func moveToTrash(_ item: ItemRecord, on db: any Database) async throws {
        let subtree = try await self.subtree(of: item, on: db)
        let from = try await self.path(of: item, on: db)
        let to = try self.config.trashPath + "/" + item.requireID().uuidString
        if DiskIO.exists(from) {
            try DiskIO.rename(from, to)
        }
        let now = Date()
        for node in subtree {
            node.deletedAt = now
            try await node.update(on: db)
            try await self.recordChange(node, .delete, on: db)
        }
        item.isTrashRoot = true
        item.originalParentID = item.parentID
        try await item.update(on: db)
        try await ShareLinkRecord.query(on: db)
            .filter(\.$itemID ~~ subtree.compactMap(\.id))
            .filter(\.$revokedAt == nil)
            .set(\.$revokedAt, to: now)
            .update()
    }

    func trashEntries(for userID: UUID, on db: (any Database)? = nil) async throws -> [ItemRecord] {
        let db = db ?? self.database
        let spaceIDs = try await self.accessibleSpaces(for: userID, on: db).filter(\.canWrite).map(\.spaceID)
        return try await ItemRecord.query(on: db)
            .filter(\.$spaceID ~~ spaceIDs)
            .filter(\.$isTrashRoot == true)
            .sort(\.$deletedAt, .descending)
            .all()
    }

    /// Puts a trashed item back where it was, or in the top folder if that's gone. A name
    /// that's been taken in the meantime gets " (restored)".
    func restore(_ itemID: UUID, by actor: Actor) async throws -> ItemRecord {
        let result = try await self.exclusive {
            try await self.database.writeTransaction { db in
                guard let item = try await ItemRecord.find(itemID, on: db), item.isTrashRoot,
                      let access = try await self.access(userID: actor.userID, spaceID: item.spaceID, on: db),
                      access.canWrite
                else { throw AtticError.notFound() }
                var parentID = item.originalParentID
                if let candidate = parentID {
                    let parent = try await ItemRecord.find(candidate, on: db)
                    if parent == nil || parent?.isDeleted == true || parent?.spaceID != item.spaceID {
                        parentID = nil
                    }
                }
                if parentID == nil {
                    guard let space = try await SpaceRecord.find(item.spaceID, on: db) else { throw AtticError.notFound() }
                    parentID = space.rootItemID
                }
                guard let parentID, let parent = try await ItemRecord.find(parentID, on: db) else {
                    throw AtticError.notFound()
                }
                var name = item.name
                var attempt = 1
                let folder = try await self.path(of: parent, on: db)
                while try await self.liveChild(named: name, in: parentID, on: db) != nil || DiskIO.exists(folder + "/" + name) {
                    let base = (item.name as NSString).deletingPathExtension
                    let ext = (item.name as NSString).pathExtension
                    let suffix = attempt == 1 ? " (restored)" : " (restored \(attempt))"
                    name = base + suffix + (ext.isEmpty ? "" : "." + ext)
                    attempt += 1
                }
                let subtree = try await self.subtree(of: item, includeDeleted: true, on: db)
                let from = try self.config.trashPath + "/" + item.requireID().uuidString
                try DiskIO.moveToFreeName(from, folder + "/" + name)
                item.isTrashRoot = false
                item.parentID = parentID
                item.originalParentID = nil
                item.name = name
                item.metadataVersion += 1
                let deletedAt = item.deletedAt
                for node in subtree where node.deletedAt == deletedAt {
                    node.deletedAt = nil
                    if node.id == item.id {
                        node.isTrashRoot = false
                        node.parentID = parentID
                        node.name = name
                        node.metadataVersion = item.metadataVersion
                        node.originalParentID = nil
                    }
                    try await node.save(on: db)
                    try await self.recordChange(node, .upsert, on: db)
                }
                return item
            }
        }
        await self.didCommitChanges()
        return result
    }

    /// Deletes trashed items for good once they've been in the trash `days` days.
    func purgeTrash(olderThan days: Int) async throws -> Int {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let (count, files) = try await self.exclusive {
            try await self.backgroundDatabase.writeTransaction { db in
                let roots = try await ItemRecord.query(on: db)
                    .filter(\.$isTrashRoot == true)
                    .filter(\.$deletedAt < cutoff)
                    .all()
                var owners: Set<UUID> = []
                var files: [String] = []
                for root in roots {
                    files += try await self.purge(root, on: db)
                    if let space = try await SpaceRecord.find(root.spaceID, on: db) {
                        owners.insert(space.$owner.id)
                    }
                }
                for owner in owners {
                    try await self.recomputeUsage(ownerID: owner, on: db)
                }
                return (roots.count, files)
            }
        }
        Self.removeFiles(files)
        return count
    }

    /// Empties the trash now (or one item of it).
    func emptyTrash(_ itemID: UUID?, by actor: Actor) async throws {
        let files = try await self.exclusive {
            try await self.database.writeTransaction { db in
                let entries = try await self.trashEntries(for: actor.userID, on: db).filter { itemID == nil || $0.id == itemID }
                var owners: Set<UUID> = []
                var files: [String] = []
                for root in entries {
                    files += try await self.purge(root, on: db)
                    if let space = try await SpaceRecord.find(root.spaceID, on: db) {
                        owners.insert(space.$owner.id)
                    }
                }
                for owner in owners {
                    try await self.recomputeUsage(ownerID: owner, on: db)
                }
                return files
            }
        }
        Self.removeFiles(files)
    }

    /// Drops a trash root's rows. Returns the files to delete once the transaction commits:
    /// deleting a big folder from disk takes long, and nothing else may write meanwhile.
    private func purge(_ root: ItemRecord, on db: any Database) async throws -> [String] {
        let ids = try await self.trashedSubtree(of: root, on: db).compactMap(\.id)
        var files = [self.config.trashPath + "/" + (try root.requireID().uuidString)]
        for id in ids {
            files.append(self.config.versionsPath + "/" + id.uuidString)
            files.append(self.config.thumbnailsPath + "/" + id.uuidString.lowercased())
        }
        try await VersionRecord.query(on: db).filter(\.$itemID ~~ ids).delete()
        try await ShareLinkRecord.query(on: db).filter(\.$itemID ~~ ids).delete()
        try await ItemRecord.query(on: db).filter(\.$id ~~ ids).delete()
        return files
    }

    /// What went to the trash with `root`. Something deleted from the folder before the
    /// folder itself is in the trash on its own, with its own files and its own 30 days.
    private func trashedSubtree(of root: ItemRecord, on db: any Database) async throws -> [ItemRecord] {
        var result = [root]
        var frontier = [try root.requireID()]
        while !frontier.isEmpty {
            let children = try await ItemRecord.query(on: db)
                .filter(\.$parentID ~~ frontier)
                .filter(\.$isTrashRoot == false)
                .all()
            result.append(contentsOf: children)
            frontier = children.filter { $0.kind == .folder }.compactMap(\.id)
        }
        return result
    }

    /// Deletes files from disk, outside any transaction.
    static func removeFiles(_ paths: [String]) {
        for path in paths {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
