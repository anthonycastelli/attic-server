import AtticAPI
import Fluent
import SQLKit
import Foundation
import Vapor

/// A mutex for async code. Every write to the tree (API, watcher, MCP) holds it, so the
/// disk and the index never disagree halfway through an operation.
actor AsyncLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !self.locked {
            self.locked = true
            return
        }
        await withCheckedContinuation { self.waiters.append($0) }
    }

    /// Takes the lock only if nobody holds it.
    func tryLock() -> Bool {
        if self.locked { return false }
        self.locked = true
        return true
    }

    func unlock() {
        if self.waiters.isEmpty {
            self.locked = false
        } else {
            self.waiters.removeFirst().resume()
        }
    }
}

/// What a user may do in a space.
struct SpaceAccess: Sendable {
    var spaceID: UUID
    var kind: SpaceKind
    var ownerID: UUID
    var isOwner: Bool
    var role: SpaceRole
    var diskName: String
    var rootItemID: UUID?

    var canWrite: Bool { self.isOwner || self.role == .editor }
}

/// The only thing that touches the file store. All reads and writes from the API, the web
/// pages, MCP and the watcher go through here, which keeps the change feed, quotas and
/// share links reliable.
final class Store: Sendable {
    /// The index for requests, on one of the event loops' connections (one each): reads
    /// from several people run side by side instead of queueing on a single connection.
    /// Writes don't fight over SQLite's lock because they go through `exclusive`.
    /// Background work stays off it, on `backgroundDatabase`.
    var database: any Database { self.requestDatabase() }
    private let requestDatabase: @Sendable () -> any Database
    /// For long background work (folder scans, nightly jobs, moves): a connection of its
    /// own, so requests never queue behind a scan, which made them fail after the pool's
    /// 10-second wait. The same database as `database` when it's in memory.
    let backgroundDatabase: any Database
    let config: AtticConfig
    let settings: SettingsStore
    let notifier: ChangeNotifier
    let logger: Logger
    private let lock = AsyncLock()

    init(
        database: @escaping @Sendable () -> any Database,
        backgroundDatabase: any Database,
        config: AtticConfig,
        settings: SettingsStore,
        notifier: ChangeNotifier,
        logger: Logger,
    ) {
        self.requestDatabase = database
        self.backgroundDatabase = backgroundDatabase
        self.config = config
        self.settings = settings
        self.notifier = notifier
        self.logger = logger
    }

    /// Runs `body` holding the store's write lock, or returns nil without running it if
    /// someone else holds it. For best-effort writes that a request makes in passing.
    func exclusiveIfIdle<T: Sendable>(_ body: () async throws -> T) async throws -> T? {
        guard await self.lock.tryLock() else { return nil }
        do {
            let result = try await body()
            await self.lock.unlock()
            return result
        } catch {
            await self.lock.unlock()
            throw error
        }
    }

    /// Runs `body` holding the store's write lock. Every write that can take long (scans,
    /// nightly jobs) holds it, so a request that waits here waits without a database
    /// connection. Waiting on SQLite's own write lock instead holds the connection, and
    /// SQLiteNIO's busy handler spins until the lock frees: every request queued for that
    /// connection then fails after the pool's 10-second wait.
    func exclusive<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        await self.lock.lock()
        do {
            let result = try await body()
            await self.lock.unlock()
            return result
        } catch {
            await self.lock.unlock()
            throw error
        }
    }

    // MARK: - Spaces

    /// Creates a user's personal space and its folder on disk.
    @discardableResult
    func createPersonalSpace(for user: UserRecord, on db: any Database) async throws -> SpaceRecord {
        let userID = try user.requireID()
        let space = SpaceRecord(kind: .personal, ownerID: userID, diskName: user.username)
        try await space.create(on: db)
        let path = self.config.usersPath + "/" + user.username
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let root = try await self.indexNewItem(
            at: path,
            spaceID: space.requireID(),
            parentID: nil,
            name: user.username,
            on: db,
        )
        space.rootItemID = try root.requireID()
        try await space.update(on: db)
        return space
    }

    func personalSpace(of userID: UUID, on db: (any Database)? = nil) async throws -> SpaceRecord {
        guard let space = try await SpaceRecord.query(on: db ?? self.database)
            .filter(\.$kind == .personal)
            .filter(\.$owner.$id == userID)
            .first()
        else { throw AtticError.notFound("Space") }
        return space
    }

    /// Every space a user can see: their own, shared folders they own, and shared folders
    /// they were invited to.
    func accessibleSpaces(for userID: UUID, on db: (any Database)? = nil) async throws -> [SpaceAccess] {
        let db = db ?? self.database
        let owned = try await SpaceRecord.query(on: db).filter(\.$owner.$id == userID).all()
        let memberships = try await SpaceMemberRecord.query(on: db).filter(\.$user.$id == userID).all()
        var result = try owned.map { space in
            try SpaceAccess(
                spaceID: space.requireID(),
                kind: space.kind,
                ownerID: userID,
                isOwner: true,
                role: .editor,
                diskName: space.diskName,
                rootItemID: space.rootItemID,
            )
        }
        let memberSpaceIDs = memberships.map(\.$space.id).filter { id in !result.contains { $0.spaceID == id } }
        if !memberSpaceIDs.isEmpty {
            let spaces = try await SpaceRecord.query(on: db).filter(\.$id ~~ memberSpaceIDs).all()
            for space in spaces {
                let spaceID = try space.requireID()
                guard let membership = memberships.first(where: { $0.$space.id == spaceID }) else { continue }
                result.append(SpaceAccess(
                    spaceID: spaceID,
                    kind: space.kind,
                    ownerID: space.$owner.id,
                    isOwner: false,
                    role: membership.role,
                    diskName: space.diskName,
                    rootItemID: space.rootItemID,
                ))
            }
        }
        return result
    }

    func access(userID: UUID, spaceID: UUID, on db: (any Database)? = nil) async throws -> SpaceAccess? {
        try await self.accessibleSpaces(for: userID, on: db).first { $0.spaceID == spaceID }
    }

    // MARK: - Items

    /// Loads a live item and checks the user can see it. Hidden and missing items both
    /// answer 404, so IDs can't be probed.
    func item(_ id: UUID, for userID: UUID, on db: (any Database)? = nil) async throws -> (ItemRecord, SpaceAccess) {
        let db = db ?? self.database
        guard let item = try await ItemRecord.find(id, on: db), !item.isDeleted,
              let access = try await self.access(userID: userID, spaceID: item.spaceID, on: db)
        else { throw AtticError.notFound() }
        return (item, access)
    }

    func spaceRoot(_ spaceID: UUID, on db: any Database) async throws -> String {
        guard let space = try await SpaceRecord.find(spaceID, on: db) else { throw AtticError.notFound("Space") }
        return self.spacePath(kind: space.kind, diskName: space.diskName)
    }

    func spacePath(kind: SpaceKind, diskName: String) -> String {
        switch kind {
        case .personal: self.config.usersPath + "/" + diskName
        case .shared: self.config.sharedPath + "/" + diskName
        }
    }

    /// The item's absolute path on disk, found by walking up its parents. Items store only
    /// their parent and name, so a folder rename never cascades to its children.
    func path(of item: ItemRecord, on db: (any Database)? = nil) async throws -> String {
        let db = db ?? self.database
        var components: [String] = []
        var current: ItemRecord? = item
        var depth = 0
        while let node = current {
            depth += 1
            guard depth < 512 else { throw AtticError(.internalError, "The folder tree has a cycle.") }
            if node.isTrashRoot {
                let base = self.config.trashPath + "/" + (try node.requireID().uuidString)
                return ([base] + components.reversed()).joined(separator: "/")
            }
            guard let parentID = node.parentID else {
                let base = try await self.spaceRoot(node.spaceID, on: db)
                return ([base] + components.reversed()).joined(separator: "/")
            }
            components.append(node.name)
            current = try await ItemRecord.find(parentID, on: db)
        }
        throw AtticError(.internalError, "An item's parent is missing.")
    }

    /// Indexes a file or folder that already exists on disk, writing its new ID into the
    /// extended attribute.
    @discardableResult
    func indexNewItem(
        at path: String,
        spaceID: UUID,
        parentID: UUID?,
        name: String,
        contentHash: String? = nil,
        on db: any Database,
    ) async throws -> ItemRecord {
        guard let stat = DiskIO.stat(path) else { throw AtticError.notFound("File") }
        let kind: ItemKind = stat.isDirectory ? .folder : stat.isSymlink ? .symlink : .file
        let item = ItemRecord(
            id: UUID(),
            spaceID: spaceID,
            parentID: parentID,
            name: name,
            kind: kind,
            size: kind == .file ? stat.size : 0,
            fsMtime: stat.mtime,
            inode: stat.inode,
            contentHash: contentHash,
        )
        item.modifiedAt = Date(timeIntervalSince1970: stat.mtime)
        DiskIO.writeID(try item.requireID(), to: path)
        try await item.create(on: db)
        try await self.recordChange(item, .upsert, on: db)
        return item
    }

    /// Children of a folder, live only, sorted by name for stable paging.
    func children(of parentID: UUID, after cursor: String?, limit: Int, on db: (any Database)? = nil) async throws
        -> (items: [ItemRecord], nextCursor: String?)
    {
        var query = ItemRecord.query(on: db ?? self.database)
            .filter(\.$parentID == parentID)
            .filter(\.$deletedAt == nil)
            .sort(\.$name)
            .limit(limit + 1)
        if let cursor {
            query = query.filter(\.$name > cursor)
        }
        var items = try await query.all()
        var next: String?
        if items.count > limit {
            items.removeLast()
            next = items.last?.name
        }
        return (items, next)
    }

    func liveChild(named name: String, in parentID: UUID, on db: any Database) async throws -> ItemRecord? {
        try await ItemRecord.query(on: db)
            .filter(\.$parentID == parentID)
            .filter(\.$name == name)
            .filter(\.$deletedAt == nil)
            .first()
    }

    /// The item and every live descendant (for moves across spaces, trash and restore).
    func subtree(of item: ItemRecord, includeDeleted: Bool = false, on db: any Database) async throws -> [ItemRecord] {
        var result = [item]
        var frontier = [try item.requireID()]
        while !frontier.isEmpty {
            var query = ItemRecord.query(on: db).filter(\.$parentID ~~ frontier)
            if !includeDeleted {
                query = query.filter(\.$deletedAt == nil)
            }
            let children = try await query.all()
            result.append(contentsOf: children)
            frontier = children.filter { $0.kind == .folder }.compactMap(\.id)
        }
        return result
    }

    // MARK: - Changes

    /// Appends to the change log. Call inside the transaction that made the change; the
    /// waiting long-polls are woken once it commits.
    func recordChange(_ item: ItemRecord, _ op: ChangeOp, forUser userID: UUID? = nil, on db: any Database) async throws {
        let change = try ChangeRecord(spaceID: item.spaceID, itemID: item.requireID(), op: op, userID: userID)
        try await change.create(on: db)
    }

    /// Wakes long-polls after a transaction that recorded changes has committed.
    func didCommitChanges() async {
        let latest = (try? await self.latestSeq()) ?? 0
        await self.notifier.publish(latest)
    }

    func latestSeq(on db: (any Database)? = nil) async throws -> Int64 {
        let db = db ?? self.database
        // When every row has been compacted away, the log still goes on from there.
        let newest = try await ChangeRecord.query(on: db).max(\.$id) ?? 0
        return try await max(newest, self.compactedThrough(on: db))
    }

    // MARK: - Usage

    /// Recomputes a user's used bytes from the index: live and trashed files in every space
    /// they own, plus kept versions. Run in the same transaction as each commit, delete
    /// and purge, so it can't drift; the nightly job corrects anything that slipped past.
    @discardableResult
    func recomputeUsage(ownerID: UUID, on db: any Database) async throws -> Int64 {
        let spaceIDs = try await SpaceRecord.query(on: db).filter(\.$owner.$id == ownerID).all().compactMap(\.id)
        guard !spaceIDs.isEmpty else { return 0 }
        let files = try await ItemRecord.query(on: db)
            .filter(\.$spaceID ~~ spaceIDs)
            .filter(\.$kind == .file)
            .sum(\.$size) ?? 0
        let versions = try await VersionRecord.query(on: db).filter(\.$spaceID ~~ spaceIDs).sum(\.$size) ?? 0
        let used = files + versions
        try await UserRecord.query(on: db).filter(\.$id == ownerID).set(\.$usedBytes, to: used).update()
        return used
    }

    /// Adds to a user's used bytes in the same transaction as the write that used them.
    func addUsage(_ bytes: Int64, ownerID: UUID, on db: any Database) async throws {
        guard bytes != 0 else { return }
        guard let sql = db as? any SQLDatabase else {
            try await self.recomputeUsage(ownerID: ownerID, on: db)
            return
        }
        try await sql.update(UserRecord.schema)
            .set(SQLIdentifier("used_bytes"), to: SQLBinaryExpression(
                left: SQLIdentifier("used_bytes"), op: SQLBinaryOperator.add, right: SQLBind(bytes),
            ))
            .where(SQLIdentifier("id"), .equal, SQLBind(ownerID))
            .run()
    }

    /// Refuses a write that would take the space's owner over quota, or the volume below
    /// its free-space reserve.
    func checkRoom(forAdditional bytes: Int64, ownerID: UUID, on db: any Database) async throws {
        guard bytes > 0 else { return }
        guard let owner = try await UserRecord.find(ownerID, on: db) else { throw AtticError.notFound("User") }
        if let quota = owner.quotaBytes, bytes > quota - owner.usedBytes {
            throw AtticError(.quotaExceeded, "Not enough space on Attic.")
        }
        let settings = try await self.settings.current()
        if let volume = DiskIO.volume(self.config.dataPath) {
            let reserve = Int64(Double(volume.totalBytes) * settings.reserveFraction)
            if volume.freeBytes - bytes < reserve {
                throw AtticError(.volumeFull, "The server's disk is nearly full.")
            }
        }
    }
}

extension Application {
    private struct StoreKey: StorageKey {
        typealias Value = Store
    }

    var store: Store {
        if let store = self.storage[StoreKey.self] { return store }
        // An in-memory database (tests, --dev) has no second copy to open. Each use of
        // `database` picks an event loop's connection, so requests spread over all of them.
        let databases = self.databases
        let logger = self.logger
        let store = Store(
            database: { databases.database(logger: logger, on: databases.eventLoopGroup.any())! },
            backgroundDatabase: self.attic.usesDatabaseFile ? self.db(.background) : self.db,
            config: self.attic,
            settings: self.settings,
            notifier: self.changeNotifier,
            logger: self.logger,
        )
        self.storage[StoreKey.self] = store
        return store
    }
}

extension Request {
    var store: Store { self.application.store }
}
