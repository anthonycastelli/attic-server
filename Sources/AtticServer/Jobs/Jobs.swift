import AtticAPI
import Fluent
import Foundation
import SQLKit
import Vapor

/// Housekeeping on a timer: hourly upload expiry and hashing, and a nightly pass that
/// corrects quotas, compacts the change log, empties old trash and backs up the index.
final class Jobs: @unchecked Sendable {
    private weak var app: Application?
    private var task: Task<Void, Never>?

    init(app: Application) {
        self.app = app
    }

    func start() {
        self.task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.hourly()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func stop() {
        self.task?.cancel()
    }

    func hourly() async {
        guard let app = self.app else { return }
        // Mid-move the index stays as the move file has it: no trash emptying or tidying.
        guard !app.moveMode.isMoving else { return }
        do {
            try await app.store.expireUploads()
            _ = try await app.reconciler.hashPending(limit: 1000)
            let last = try await app.marker(Markers.lastNightly).flatMap(AtticJSON.parse) ?? .distantPast
            if Date().timeIntervalSince(last) > 23 * 3600 {
                try await Self.nightly(app)
                try await app.setMarker(Markers.lastNightly, AtticJSON.format(Date()))
            }
        } catch {
            app.logger.error("Scheduled job failed: \(error)")
            await app.recentErrors.add("Scheduled job failed: \(error)")
        }
    }

    static func nightly(_ app: Application) async throws {
        let settings = try await app.settings.current()
        // Re-walk usage: corrects anything that drifted.
        for user in try await UserRecord.query(on: app.store.backgroundDatabase).all() {
            _ = try await app.store.exclusive {
                try await app.store.recomputeUsage(ownerID: user.requireID(), on: app.store.backgroundDatabase)
            }
        }
        try await app.store.compactChanges()
        _ = try await app.store.purgeTrash(olderThan: settings.trashDays)
        try await app.store.exclusive { try await ContentIndexer.prune(on: app.store.backgroundDatabase) }
        try await app.store.pruneCollaboration()
        app.store.purgeDeletedUsers()
        try await Backup.run(app)
    }
}

/// Nightly SQLite backups with `VACUUM INTO`, next to the index. The data folder itself
/// belongs in the NAS's own backup job.
enum Backup {
    static let keep = 7

    @discardableResult
    static func run(_ app: Application, to folder: String? = nil) async throws -> String {
        let settings = try await app.settings.current()
        let folder = folder ?? settings.backupPath ?? app.attic.backupsPath
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let path = folder + "/attic-\(stamp).sqlite"
        guard let sql = app.store.backgroundDatabase as? any SQLDatabase else { throw AtticError(.internalError, "Backups need SQLite.") }
        // A second backup in the same second replaces the first.
        try? FileManager.default.removeItem(atPath: path)
        try await sql.raw("VACUUM INTO \(literal: path)").run()
        try await app.setMarker(Markers.lastBackup, AtticJSON.format(Date()))
        // Keep the newest seven.
        let backups = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { $0.hasPrefix("attic-") && $0.hasSuffix(".sqlite") }
            .sorted(by: >)
        for old in backups.dropFirst(self.keep) {
            try? FileManager.default.removeItem(atPath: folder + "/" + old)
        }
        return path
    }
}

extension Application {
    private struct JobsKey: StorageKey {
        typealias Value = Jobs
    }

    var jobs: Jobs {
        if let jobs = self.storage[JobsKey.self] { return jobs }
        let jobs = Jobs(app: self)
        self.storage[JobsKey.self] = jobs
        return jobs
    }
}
