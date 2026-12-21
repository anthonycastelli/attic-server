import AtticAPI
import Crypto
import Fluent
import Foundation
import NIOCore

/// Serializes the writes to one upload session without blocking the others.
actor KeyedLocks {
    private var locks: [UUID: AsyncLock] = [:]

    func lock(for key: UUID) -> AsyncLock {
        if let lock = self.locks[key] { return lock }
        let lock = AsyncLock()
        self.locks[key] = lock
        return lock
    }

    func remove(_ key: UUID) {
        self.locks[key] = nil
    }
}

extension Store {
    static let uploadLocks = KeyedLocks()
    static let uploadLifetime: TimeInterval = 24 * 3600

    func partPath(_ sessionID: UUID) -> String {
        self.config.uploadsPath + "/" + sessionID.uuidString + ".part"
    }

    // MARK: - Declare

    /// Declares an upload. Refused with 507 before any bytes are sent if it would exceed
    /// the space owner's quota or the volume's reserve.
    func createUpload(_ request: CreateUploadRequest, by actor: Actor) async throws -> UploadSessionRecord {
        guard request.size >= 0, request.sha256.count == 64 else {
            throw AtticError(.badRequest, "An upload needs its size and SHA-256.")
        }
        let db = self.database
        let session = UploadSessionRecord()
        session.id = UUID()
        session.userID = actor.userID
        session.deviceName = actor.deviceName
        session.expectedSize = request.size
        session.sha256 = request.sha256.lowercased()
        session.baseContentVersion = request.baseContentVersion
        session.chunkSize = UploadSessionDTO.defaultChunkSize
        session.chunkCount = UploadSessionDTO.chunkCount(for: request.size)
        session.received = ""
        session.receivedBytes = 0
        session.expiresAt = Date().addingTimeInterval(Self.uploadLifetime)

        var replacedBytes: Int64 = 0
        let ownerID: UUID
        if let itemID = request.itemID {
            let (item, access) = try await self.item(itemID, for: actor.userID, on: db)
            guard item.kind == .file else { throw AtticError(.badRequest, "Only a file's content can be replaced.") }
            guard access.canWrite else { throw AtticError.forbidden }
            session.itemID = itemID
            session.spaceID = item.spaceID
            ownerID = access.ownerID
            if try await self.settings.current().versionsToKeep == 0 {
                replacedBytes = item.size
            }
        } else {
            guard let parentID = request.parentID, let name = request.name else {
                throw AtticError(.badRequest, "Set either itemID, or parentID and name.")
            }
            guard ItemName.isValid(name), !ItemName.isIgnored(name) else {
                throw AtticError(.invalidName, "“\(name)” can't be used as a name.")
            }
            let (parent, access) = try await self.item(parentID, for: actor.userID, on: db)
            guard parent.kind == .folder else { throw AtticError(.badRequest, "The parent isn't a folder.") }
            guard access.canWrite else { throw AtticError.forbidden }
            session.parentID = parentID
            session.name = name
            session.spaceID = parent.spaceID
            ownerID = access.ownerID
        }
        try await self.checkRoom(forAdditional: request.size - replacedBytes, ownerID: ownerID, on: db)
        try await self.exclusive { try await session.create(on: db) }
        _ = FileManager.default.createFile(atPath: self.partPath(try session.requireID()), contents: nil)
        return session
    }

    func uploadSession(_ id: UUID, for userID: UUID) async throws -> UploadSessionRecord {
        guard let session = try await UploadSessionRecord.find(id, on: self.database), session.userID == userID,
              session.expiresAt > Date()
        else { throw AtticError.notFound("Upload") }
        return session
    }

    // MARK: - Chunks

    /// Writes one chunk at its offset. Sending a chunk again overwrites it, so a client
    /// that isn't sure a chunk arrived can resend it.
    func writeChunk(_ sessionID: UUID, index: Int, data: ByteBuffer, for userID: UUID) async throws -> UploadSessionRecord {
        let lock = await Self.uploadLocks.lock(for: sessionID)
        await lock.lock()
        defer { Task { await lock.unlock() } }
        let session = try await self.uploadSession(sessionID, for: userID)
        guard index >= 0, index < session.chunkCount else {
            throw AtticError(.badRequest, "Chunk \(index) is out of range.")
        }
        let offset = Int64(index) * Int64(session.chunkSize)
        let expected = Int(min(Int64(session.chunkSize), session.expectedSize - offset))
        guard data.readableBytes == max(0, expected) else {
            throw AtticError(.badRequest, "Chunk \(index) should be \(expected) bytes, not \(data.readableBytes).")
        }
        guard let handle = FileHandle(forWritingAtPath: self.partPath(sessionID)) else {
            throw AtticError.notFound("Upload")
        }
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: Data(data.readableBytesView))
        var received = session.receivedChunks
        if received.insert(index).inserted {
            session.receivedBytes += Int64(expected)
        }
        session.receivedChunks = received
        // Behind the store's lock, so a scan's write waits here, not on a connection.
        try await self.exclusive { try await session.update(on: self.database) }
        return session
    }

    // MARK: - Commit

    /// Verifies the hash and swaps the new content in, in one transaction: the version
    /// row, the item, used bytes and the change log.
    func commitUpload(_ sessionID: UUID, by actor: Actor) async throws -> ItemRecord {
        let session = try await self.uploadSession(sessionID, for: actor.userID)
        guard session.receivedChunks.count == session.chunkCount || session.expectedSize == 0 else {
            throw AtticError(.uploadIncomplete, "\(session.chunkCount - session.receivedChunks.count) chunks are missing.")
        }
        let part = self.partPath(sessionID)
        let hash = try Self.sha256(ofFile: part)
        guard hash == session.sha256 else {
            throw AtticError(.hashMismatch, "The uploaded file doesn't match its SHA-256.")
        }
        let item = try await self.exclusive {
            try await self.database.writeTransaction { db in
                let item = try await self.commit(session, part: part, hash: hash, by: actor, on: db)
                try await session.delete(on: db)
                return item
            }
        }
        await Self.uploadLocks.remove(sessionID)
        await self.didCommitChanges()
        if session.itemID == nil { await self.notifyAdded(item, by: actor) }
        return item
    }

    private func commit(_ session: UploadSessionRecord, part: String, hash: String, by actor: Actor, on db: any Database)
        async throws -> ItemRecord
    {
        if let itemID = session.itemID {
            let (item, access) = try await self.item(itemID, for: actor.userID, on: db)
            guard access.canWrite else { throw AtticError.forbidden }
            if let base = session.baseContentVersion, base != item.contentVersion {
                throw try await AtticError(
                    .versionConflict,
                    "The file changed on the server.",
                    item: self.dto(item, for: actor.userID, on: db),
                )
            }
            try await self.replaceContent(of: item, with: part, hash: hash, on: db)
            try await self.recomputeUsage(ownerID: access.ownerID, on: db)
            return item
        }
        guard let parentID = session.parentID, let name = session.name else {
            throw AtticError(.badRequest, "The upload has no destination.")
        }
        let (parent, access) = try await self.item(parentID, for: actor.userID, on: db)
        guard access.canWrite else { throw AtticError.forbidden }
        if let existing = try await self.liveChild(named: name, in: parentID, on: db) {
            throw try await AtticError(
                .nameTaken,
                "An item named “\(name)” already exists.",
                item: self.dto(existing, for: actor.userID, on: db),
            )
        }
        let path = try await self.path(of: parent, on: db) + "/" + name
        try DiskIO.rename(part, path)
        let item = try await self.indexNewItem(
            at: path,
            spaceID: parent.spaceID,
            parentID: parentID,
            name: name,
            contentHash: hash,
            on: db,
        )
        // A new file only adds its size; summing every file on each commit got slower with
        // every file synced. The nightly job recounts in case anything drifted.
        try await self.addUsage(item.size, ownerID: access.ownerID, on: db)
        return item
    }

    /// Replaces a file's bytes, keeping the old content as a version if versioning is on.
    func replaceContent(of item: ItemRecord, with newFile: String, hash: String?, on db: any Database) async throws {
        let path = try await self.path(of: item, on: db)
        let itemID = try item.requireID()
        let keep = try await self.settings.current().versionsToKeep
        if keep > 0, DiskIO.exists(path) {
            let folder = self.config.versionsPath + "/" + itemID.uuidString
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try DiskIO.rename(path, folder + "/\(item.contentVersion)")
            try await VersionRecord(
                itemID: itemID,
                spaceID: item.spaceID,
                contentVersion: item.contentVersion,
                size: item.size,
                contentHash: item.contentHash,
                createdAt: item.modifiedAt,
            ).create(on: db)
            try await self.pruneVersions(of: itemID, keep: keep, on: db)
        }
        try DiskIO.rename(newFile, path)
        DiskIO.writeID(itemID, to: path)
        let stat = DiskIO.stat(path)
        item.size = stat?.size ?? 0
        item.inode = stat?.inode
        item.fsMtime = stat?.mtime ?? 0
        item.contentHash = hash
        item.contentVersion += 1
        item.modifiedAt = Date()
        try await item.update(on: db)
        try await self.recordChange(item, .upsert, on: db)
    }

    func pruneVersions(of itemID: UUID, keep: Int, on db: any Database) async throws {
        let versions = try await VersionRecord.query(on: db)
            .filter(\.$itemID == itemID)
            .sort(\.$contentVersion, .descending)
            .all()
        for version in versions.dropFirst(keep) {
            try? FileManager.default.removeItem(atPath: self.versionPath(itemID, version.contentVersion))
            try await version.delete(on: db)
        }
    }

    func versionPath(_ itemID: UUID, _ version: Int64) -> String {
        self.config.versionsPath + "/" + itemID.uuidString + "/\(version)"
    }

    // MARK: - Versions

    func versions(of itemID: UUID, for userID: UUID) async throws -> [VersionRecord] {
        _ = try await self.item(itemID, for: userID)
        return try await VersionRecord.query(on: self.database)
            .filter(\.$itemID == itemID)
            .sort(\.$contentVersion, .descending)
            .all()
    }

    /// Makes an old version current again. The current content becomes a version itself,
    /// so a restore can be undone.
    func restoreVersion(_ itemID: UUID, version: Int64, by actor: Actor) async throws -> ItemRecord {
        let item = try await self.exclusive {
            try await self.database.writeTransaction { db in
                let (item, access) = try await self.item(itemID, for: actor.userID, on: db)
                guard access.canWrite else { throw AtticError.forbidden }
                guard let record = try await VersionRecord.query(on: db)
                    .filter(\.$itemID == itemID)
                    .filter(\.$contentVersion == version)
                    .first()
                else { throw AtticError.notFound("Version") }
                try await self.checkRoom(forAdditional: record.size, ownerID: access.ownerID, on: db)
                let copy = self.config.uploadsPath + "/restore-" + UUID().uuidString
                try FileManager.default.copyItem(atPath: self.versionPath(itemID, version), toPath: copy)
                try await self.replaceContent(of: item, with: copy, hash: record.contentHash, on: db)
                try await self.recomputeUsage(ownerID: access.ownerID, on: db)
                return item
            }
        }
        await self.didCommitChanges()
        return item
    }

    // MARK: - Housekeeping

    /// Drops abandoned upload sessions and their partial files.
    func expireUploads() async throws {
        let db = self.backgroundDatabase
        let expired = try await UploadSessionRecord.query(on: db).filter(\.$expiresAt < Date()).all()
        for session in expired {
            try? FileManager.default.removeItem(atPath: self.partPath(try session.requireID()))
            try await self.exclusive { try await session.delete(on: db) }
        }
    }

    static func sha256(ofFile path: String) throws -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { throw AtticError.notFound("File") }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
