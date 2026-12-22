import AtticAPI
import Fluent
import Foundation
import Vapor

extension Store {
    /// Space someone can still use: what's left of their quota, or of the data volume above
    /// its free-space reserve, whichever is smaller. `nil` when the volume can't be read and
    /// there's no quota.
    func availableBytes(for user: UserRecord) async -> Int64? {
        let quotaLeft = user.quotaBytes.map { max(0, $0 - user.usedBytes) }
        guard let volume = DiskIO.volume(self.config.dataPath),
              let settings = try? await self.settings.current()
        else { return quotaLeft }
        let reserve = Int64(Double(volume.totalBytes) * settings.reserveFraction)
        let diskLeft = max(0, volume.freeBytes - reserve)
        return min(quotaLeft ?? diskLeft, diskLeft)
    }

    func storageReport() async throws -> StorageReport {
        let volume = DiskIO.volume(self.config.dataPath)
        let settings = try await self.settings.current()
        let users = try await UserRecord.query(on: self.database).sort(\.$usedBytes, .descending).all()
        return try StorageReport(
            volumeTotalBytes: volume?.totalBytes ?? 0,
            volumeFreeBytes: volume?.freeBytes ?? 0,
            atticUsedBytes: users.reduce(0) { $0 + $1.usedBytes },
            reserveFraction: settings.reserveFraction,
            users: users.map {
                try StorageReport.UserUsage(
                    userID: $0.requireID(),
                    username: $0.username,
                    usedBytes: $0.usedBytes,
                    quotaBytes: $0.quotaBytes,
                )
            },
        )
    }

    /// Deletes an account. Their folder goes to `.attic/trash/deleted-users/` for 30 days,
    /// where only an admin with shell access can reach it.
    func deleteUser(_ user: UserRecord) async throws {
        let userID = try user.requireID()
        try await self.exclusive {
            try await self.database.writeTransaction { db in
                let owned = try await SpaceRecord.query(on: db).filter(\.$owner.$id == userID).all()
                for space in owned where space.kind == .shared {
                    let members = try await SpaceMemberRecord.query(on: db).filter(\.$space.$id == space.requireID()).count()
                    if members > 0 {
                        throw AtticError(
                            .forbidden,
                            "\(user.displayName) owns the shared folder “\(space.diskName)”. Remove its members first.",
                        )
                    }
                }
                let stamp = Int(Date().timeIntervalSince1970)
                let holding = self.config.trashPath + "/deleted-users/\(user.username)-\(stamp)"
                try FileManager.default.createDirectory(atPath: holding, withIntermediateDirectories: true)
                for space in owned {
                    let spaceID = try space.requireID()
                    let path = self.spacePath(kind: space.kind, diskName: space.diskName)
                    if DiskIO.exists(path) {
                        try DiskIO.rename(path, holding + "/" + space.diskName)
                    }
                    let items = try await ItemRecord.query(on: db).filter(\.$spaceID == spaceID).all()
                    for item in items where item.isTrashRoot {
                        let id = try item.requireID().uuidString
                        let trashed = self.config.trashPath + "/" + id
                        if DiskIO.exists(trashed) { try DiskIO.rename(trashed, holding + "/trash-" + id) }
                    }
                    for item in items {
                        try await self.recordChange(item, .delete, on: db)
                        try? FileManager.default.removeItem(atPath: self.config.versionsPath + "/" + item.requireID().uuidString)
                    }
                    let ids = items.compactMap(\.id)
                    try await ShareLinkRecord.query(on: db).filter(\.$itemID ~~ ids).delete()
                    try await VersionRecord.query(on: db).filter(\.$spaceID == spaceID).delete()
                    try await ItemRecord.query(on: db).filter(\.$spaceID == spaceID).delete()
                    try await space.delete(on: db)
                }
                // Links they made to things in other people's shared folders.
                try await ShareLinkRecord.query(on: db).filter(\.$createdBy == userID).delete()
                try await SpaceMemberRecord.query(on: db).filter(\.$user.$id == userID).delete()
                try await DeviceRecord.query(on: db).filter(\.$user.$id == userID).delete()
                try await IdentityRecord.query(on: db).filter(\.$user.$id == userID).delete()
                try await UploadSessionRecord.query(on: db).filter(\.$userID == userID).delete()
                try await user.delete(on: db)
            }
        }
        await self.didCommitChanges()
    }

    /// Removes deleted users' folders after 30 days.
    func purgeDeletedUsers(olderThan days: Int = 30) {
        let folder = self.config.trashPath + "/deleted-users"
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        for entry in entries {
            let path = folder + "/" + entry
            if let stat = DiskIO.stat(path), Date(timeIntervalSince1970: stat.mtime) < cutoff {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }
}

/// The last few server errors, for the console's health panel.
actor RecentErrors {
    private var entries: [String] = []

    func add(_ message: String) {
        let stamp = AtticJSON.format(Date())
        self.entries.append("\(stamp) \(message)")
        if self.entries.count > 20 { self.entries.removeFirst(self.entries.count - 20) }
    }

    func all() -> [String] { self.entries.reversed() }
}

extension Application {
    private struct RecentErrorsKey: StorageKey {
        typealias Value = RecentErrors
    }

    var recentErrors: RecentErrors {
        if let errors = self.storage[RecentErrorsKey.self] { return errors }
        let errors = RecentErrors()
        self.storage[RecentErrorsKey.self] = errors
        return errors
    }

    func marker(_ key: String) async throws -> String? {
        try await MarkerRecord.find(key, on: self.db)?.value
    }

    func setMarker(_ key: String, _ value: String) async throws {
        if let marker = try await MarkerRecord.find(key, on: self.db) {
            marker.value = value
            try await marker.update(on: self.db)
        } else {
            try await MarkerRecord(key: key, value: value).create(on: self.db)
        }
    }

    func healthReport() async throws -> HealthReport {
        let helpers = await self.helpers.states()
        return try await HealthReport(
            version: self.attic.version,
            startedAt: self.startedAt,
            uptimeSeconds: Int(Date().timeIntervalSince(self.startedAt)),
            lastBackupAt: self.marker(Markers.lastBackup).flatMap(AtticJSON.parse),
            lastReconcileAt: self.marker(Markers.lastReconcile).flatMap(AtticJSON.parse),
            itemCount: ItemRecord.query(on: self.db).filter(\.$deletedAt == nil).count(),
            helpers: helpers.sorted { $0.key < $1.key }.map { .init(name: $0.key, state: $0.value.rawValue) },
            recentErrors: self.recentErrors.all(),
        )
    }
}

enum Markers {
    static let lastBackup = "backup.last"
    static let lastReconcile = "reconcile.last"
    static let lastNightly = "nightly.last"
}
