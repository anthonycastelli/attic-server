import AtticAPI
import Fluent
import Foundation
import Logging

/// Brings the index in line with the disk after changes made outside the apps, over SMB
/// or in a shell. The file system is the source of truth whenever the two disagree.
///
/// Each folder is compared with its index rows: an entry's `user.attic.id` attribute (or,
/// if a tool stripped it, its inode) says which item it is, so a rename or move keeps
/// the item's ID. Items that turn up nowhere are deleted only after the whole batch has
/// been scanned, so a move between two folders in the batch is never seen as a delete.
final class Reconciler: Sendable {
    let store: Store
    let logger: Logger
    /// Files whose size or modification time changed within this window are still being
    /// written; they're picked up on a later pass.
    let settleInterval: TimeInterval

    init(store: Store, logger: Logger, settleInterval: TimeInterval = 5) {
        self.store = store
        self.logger = logger
        self.settleInterval = settleInterval
    }

    struct Summary: Sendable, Equatable {
        var created = 0
        var updated = 0
        var deleted = 0
        var unsettled = 0
        var foldersScanned = 0
        /// The folders with files still being written, to look at again.
        var unsettledFolders: Set<String> = []
    }

    private final class Batch: @unchecked Sendable {
        var claimed: Set<UUID> = []
        var unseen: [UUID: ItemRecord] = [:]
        var touchedSpaces: Set<UUID> = []
        var summary = Summary()
    }

    /// Scans every space from the top: at start-up, every 6 hours and after an inotify
    /// queue overflow.
    @discardableResult
    func fullScan() async throws -> Summary {
        let spaces = try await SpaceRecord.query(on: self.store.backgroundDatabase).all()
        let folders = spaces.map { self.store.spacePath(kind: $0.kind, diskName: $0.diskName) }
        return try await self.scan(folders: folders, recursive: true)
    }

    /// Scans the given folders: the ones inotify reported, in one batch.
    @discardableResult
    func scan(folders: [String], recursive: Bool) async throws -> Summary {
        let batch = Batch()
        var queue = folders
        var visited: Set<String> = []
        while let path = queue.first {
            queue.removeFirst()
            guard visited.insert(path).inserted else { continue }
            let subfolders = try await self.store.exclusive {
                try await self.reconcile(folder: path, batch: batch)
            }
            if recursive {
                queue.append(contentsOf: subfolders)
            }
        }
        try await self.store.exclusive {
            try await self.finish(batch)
        }
        await self.store.didCommitChanges()
        return batch.summary
    }

    /// Finds the index row for a folder on disk from its path.
    private func folderItem(at path: String, on db: any Database) async throws -> ItemRecord? {
        if let id = DiskIO.readID(path), let item = try await ItemRecord.find(id, on: db), !item.isDeleted,
           try await self.store.path(of: item, on: db) == path
        {
            return item
        }
        // A space root without its attribute (restored from a backup, for example).
        for space in try await SpaceRecord.query(on: db).all()
            where self.store.spacePath(kind: space.kind, diskName: space.diskName) == path
        {
            if let rootID = space.rootItemID, let root = try await ItemRecord.find(rootID, on: db) {
                DiskIO.writeID(rootID, to: path)
                return root
            }
        }
        return nil
    }

    /// Reconciles one folder's direct entries. Returns its subfolders' paths.
    private func reconcile(folder path: String, batch: Batch) async throws -> [String] {
        // A folder that can't be listed (its disk isn't mounted, say) is not an empty one:
        // taking it for empty would drop everything in it, with its links and versions.
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            if !DiskIO.isGone(path) { self.logger.warning("Couldn't list \(path): \(error). Leaving its index as it is.") }
            return []
        }
        // Who each entry says it is, known before any is matched by name.
        var tags: [String: UUID] = [:]
        for name in entries where !ItemName.isIgnored(name) { tags[name] = DiskIO.readID(path + "/" + name) }
        let tagged = tags
        return try await self.store.backgroundDatabase.writeTransaction { db in
            guard let folder = try await self.folderItem(at: path, on: db), folder.kind == .folder else { return [] }
            let folderID = try folder.requireID()
            batch.summary.foldersScanned += 1
            let indexed = try await ItemRecord.query(on: db)
                .filter(\.$parentID == folderID)
                .filter(\.$deletedAt == nil)
                .all()
            var notYetSeen = Dictionary(uniqueKeysWithValues: indexed.compactMap { item in item.id.map { ($0, item) } })
            var subfolders: [String] = []
            let now = Date().timeIntervalSince1970

            for name in entries.sorted() where !ItemName.isIgnored(name) {
                let entryPath = path + "/" + name
                guard let stat = DiskIO.stat(entryPath) else { continue }
                if !ItemName.isValid(name) { continue }
                let item = try await self.match(name: name, path: entryPath, stat: stat, folder: folder, tags: tagged, batch: batch, on: db)

                if let item {
                    let itemID = try item.requireID()
                    batch.claimed.insert(itemID)
                    notYetSeen[itemID] = nil
                    batch.unseen[itemID] = nil
                    let settling = stat.isRegular && now - stat.mtime < self.settleInterval
                        && (stat.size != item.size || stat.mtime != item.fsMtime)
                    if settling {
                        batch.summary.unsettled += 1
                        batch.summary.unsettledFolders.insert(path)
                    } else if try await self.update(item, name: name, folder: folder, stat: stat, on: db) {
                        batch.touchedSpaces.insert(folder.spaceID)
                        batch.summary.updated += 1
                    }
                } else {
                    if stat.isRegular, now - stat.mtime < self.settleInterval {
                        // Still being copied in over SMB: tell clients once it's stable.
                        batch.summary.unsettled += 1
                        batch.summary.unsettledFolders.insert(path)
                        continue
                    }
                    let created = try await self.store.indexNewItem(
                        at: entryPath,
                        spaceID: folder.spaceID,
                        parentID: folderID,
                        name: name,
                        on: db,
                    )
                    try batch.claimed.insert(created.requireID())
                    batch.touchedSpaces.insert(folder.spaceID)
                    batch.summary.created += 1
                }
                if stat.isDirectory {
                    subfolders.append(entryPath)
                }
            }
            for (id, item) in notYetSeen where !batch.claimed.contains(id) {
                batch.unseen[id] = item
            }
            return subfolders
        }
    }

    /// Which existing item a directory entry is, if any.
    private func match(
        name: String, path: String, stat: DiskIO.Stat, folder: ItemRecord, tags: [String: UUID], batch: Batch, on db: any Database,
    ) async throws -> ItemRecord? {
        let kind: ItemKind = stat.isDirectory ? .folder : stat.isSymlink ? .symlink : .file
        if let id = tags[name], !batch.claimed.contains(id),
           let item = try await ItemRecord.find(id, on: db), !item.isDeleted
        {
            if item.inode == stat.inode || item.inode == nil {
                return item
            }
            // Same ID, different inode: either an atomic save (temp file renamed over the
            // original, which counts as an edit of the same item) or a copy that carried the
            // attribute along. A copy leaves the original in place.
            let originalPath = try await self.store.path(of: item, on: db)
            if originalPath != path, let original = DiskIO.stat(originalPath), original.inode == item.inode,
               DiskIO.readID(originalPath) == id
            {
                return nil // indexed as a new item, with a new ID
            }
            return item
        }
        // The attribute was stripped: fall back to the inode within the same space. File
        // systems give a deleted file's inode to a new one, so a file must also be unchanged.
        if let item = try await ItemRecord.query(on: db)
            .filter(\.$inode == stat.inode)
            .filter(\.$spaceID == folder.spaceID)
            .filter(\.$deletedAt == nil)
            .first(),
            let itemID = item.id, !batch.claimed.contains(itemID),
            item.kind == kind, kind != .file || (item.size == stat.size && item.fsMtime == stat.mtime)
        {
            DiskIO.writeID(itemID, to: path)
            return item
        }
        // Deleted and written again under the same name, as many apps save over SMB: still
        // the same item, with its links and versions. Unless the original is here under a
        // new name, which its tag says.
        if let item = try await self.store.liveChild(named: name, in: folder.requireID(), on: db), let itemID = item.id,
           item.kind == kind, !batch.claimed.contains(itemID), !tags.values.contains(itemID)
        {
            DiskIO.writeID(itemID, to: path)
            return item
        }
        return nil
    }

    /// Applies a rename, move or content change found on disk. Returns whether anything changed.
    private func update(_ item: ItemRecord, name: String, folder: ItemRecord, stat: DiskIO.Stat, on db: any Database)
        async throws -> Bool
    {
        var changed = false
        if item.parentID != folder.id || item.name != name || item.spaceID != folder.spaceID {
            if item.spaceID != folder.spaceID {
                // Moved between spaces over SMB: the subtree follows.
                for node in try await self.store.subtree(of: item, on: db) where node.id != item.id {
                    try await ChangeRecord(spaceID: node.spaceID, itemID: node.requireID(), op: .delete).create(on: db)
                    node.spaceID = folder.spaceID
                    try await node.update(on: db)
                    try await self.store.recordChange(node, .upsert, on: db)
                }
                try await ChangeRecord(spaceID: item.spaceID, itemID: item.requireID(), op: .delete).create(on: db)
                item.spaceID = folder.spaceID
            }
            item.parentID = folder.id
            item.name = name
            item.metadataVersion += 1
            changed = true
        }
        if item.kind == .file, stat.size != item.size || stat.mtime != item.fsMtime {
            item.size = stat.size
            item.fsMtime = stat.mtime
            item.contentHash = nil
            item.contentVersion += 1
            item.modifiedAt = Date(timeIntervalSince1970: stat.mtime)
            changed = true
        }
        if item.inode != stat.inode {
            item.inode = stat.inode
            try await item.update(on: db)
        }
        if changed {
            try await item.update(on: db)
            try await self.store.recordChange(item, .upsert, on: db)
        }
        return changed
    }

    /// Deletes items that weren't found anywhere in the batch, after checking their
    /// last-known path one more time.
    private func finish(_ batch: Batch) async throws {
        let files = try await self.store.backgroundDatabase.writeTransaction { db -> [String] in
            var files: [String] = []
            for (id, item) in batch.unseen where !batch.claimed.contains(id) {
                guard let current = try await ItemRecord.find(id, on: db), !current.isDeleted else { continue }
                let path = try await self.store.path(of: current, on: db)
                if DiskIO.exists(path) {
                    if DiskIO.readID(path) == id { continue }
                } else {
                    // Only what's certainly deleted: not what a failed or unmounted disk hides.
                    let root = try await self.store.spaceRoot(current.spaceID, on: db)
                    guard DiskIO.isGone(path), DiskIO.stat(root)?.isDirectory == true else { continue }
                }
                // Gone from disk, so not in the trash either: drop the rows. The change log
                // still names the IDs, and clients see them as deleted.
                let subtree = try await self.store.subtree(of: current, on: db)
                let ids = subtree.compactMap(\.id)
                for node in subtree {
                    try await self.store.recordChange(node, .delete, on: db)
                }
                // Deleted once the transaction commits, not while it holds the write lock.
                files += ids.map { self.store.config.versionsPath + "/" + $0.uuidString }
                try await VersionRecord.query(on: db).filter(\.$itemID ~~ ids).delete()
                try await ShareLinkRecord.query(on: db).filter(\.$itemID ~~ ids).delete()
                try await ItemRecord.query(on: db).filter(\.$id ~~ ids).delete()
                batch.touchedSpaces.insert(item.spaceID)
                batch.summary.deleted += 1
            }
            var owners: Set<UUID> = []
            for spaceID in batch.touchedSpaces {
                if let space = try await SpaceRecord.find(spaceID, on: db) {
                    owners.insert(space.$owner.id)
                }
            }
            for owner in owners {
                try await self.store.recomputeUsage(ownerID: owner, on: db)
            }
            return files
        }
        Store.removeFiles(files)
    }

    /// Hashes files the watcher found, in the background. Doesn't change versions.
    func hashPending(limit: Int = 200) async throws -> Int {
        let pending = try await ItemRecord.query(on: self.store.backgroundDatabase)
            .filter(\.$kind == .file)
            .filter(\.$contentHash == nil)
            .filter(\.$deletedAt == nil)
            .limit(limit)
            .all()
        var count = 0
        for item in pending {
            let path = try await self.store.path(of: item, on: self.store.backgroundDatabase)
            guard let hash = try? Store.sha256(ofFile: path) else { continue }
            let version = item.contentVersion
            try await self.store.exclusive {
                guard let fresh = try await ItemRecord.find(item.requireID(), on: self.store.backgroundDatabase),
                      fresh.contentVersion == version
                else { return }
                fresh.contentHash = hash
                try await fresh.update(on: self.store.backgroundDatabase)
            }
            count += 1
        }
        return count
    }
}
