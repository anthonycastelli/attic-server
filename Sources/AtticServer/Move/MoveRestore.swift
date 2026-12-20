import Fluent
import FluentSQLiteDriver
import Foundation
import Vapor

/// Moving Attic to another NAS, the new NAS's half. A restore happens in two parts:
/// `stage` opens and checks the move file while this install runs, and puts what passes
/// in `move/pending`; `applyPending` swaps it in at the next start, before the database
/// opens. Nothing is deleted: what it replaces is kept in `move/replaced-<time>`.
enum MoveRestore {
    struct Found: Encodable, Sendable {
        var path: String
        var display: String
        var serverName: String?
        var createdAt: String?
        var problem: String?
    }

    struct Request: Sendable {
        var bundlePath: String
        var passphrase: String
        /// The home address to use from now on, when it's the server's own `.local` name.
        var lanURL: String?
        /// Restore even though some indexed files weren't found.
        var acceptMissing = false
    }

    struct Outcome: Sendable {
        var manifest: MoveBundle.Manifest
        var report: FileIdentityCheck.Report
    }

    enum Failure: Error, CustomStringConvertible {
        case refused(String)
        /// The file is good, but some of what the index lists isn't on this NAS yet.
        case filesMissing(MoveBundle.Manifest, FileIdentityCheck.Report)

        var description: String {
            switch self {
            case let .refused(reason): reason
            case let .filesMissing(_, report):
                "\(report.missing) of \(report.checked) files and folders the index lists aren't in this NAS's Attic folder."
            }
        }
    }

    static func moveFolder(_ config: AtticConfig) -> String { config.systemPath + "/move" }
    static func pendingFolder(_ config: AtticConfig) -> String { self.moveFolder(config) + "/pending" }
    static func restoredFile(_ config: AtticConfig) -> String { self.moveFolder(config) + "/restored.json" }
    static func repairFlag(_ config: AtticConfig) -> String { self.moveFolder(config) + "/check-files" }

    /// Move files in the data folder, where a copy of the old NAS's folder puts them, or
    /// at its top, where it's easy to drop a downloaded one.
    static func findBundles(_ config: AtticConfig) -> [Found] {
        var found: [Found] = []
        for folder in [MoveExport.folder(config), config.dataPath] {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted(by: >)
                where name.hasSuffix("." + MoveBundle.fileExtension)
            {
                let path = folder + "/" + name
                let display = config.displayPath(path)
                do {
                    let header = try MoveBundle.readHeader(at: path)
                    found.append(Found(
                        path: path, display: display, serverName: header.serverName,
                        createdAt: header.createdAt.formatted(date: .abbreviated, time: .shortened),
                    ))
                } catch {
                    found.append(Found(path: path, display: display, problem: "\(error)"))
                }
            }
        }
        return found
    }

    /// Opens and checks the file; on success, it's ready to swap in at the next start.
    static func stage(
        _ request: Request, config: AtticConfig, knownMigrations: Set<String>, logger: Logger,
    ) async throws -> Outcome {
        guard FileManager.default.fileExists(atPath: request.bundlePath) else {
            throw Failure.refused("The move file isn't there any more.")
        }
        let work = self.moveFolder(config) + "/staging-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: work) }

        let manifest: MoveBundle.Manifest
        do {
            (_, manifest) = try MoveBundle.extract(request.bundlePath, passphrase: request.passphrase, into: work)
        } catch let error as MoveError {
            throw Failure.refused(error.description)
        }

        let identity: ServerIdentity
        do {
            identity = try JSONDecoder().decode(ServerIdentity.self, from: Data(contentsOf: URL(fileURLWithPath: work + "/identity.json")))
        } catch {
            throw Failure.refused("The server's keys in the file are damaged.")
        }
        guard identity.serverID == manifest.serverID else {
            throw Failure.refused("The keys in the file belong to another server.")
        }

        let connection = try await SQLiteConnection.open(storage: .file(path: work + "/attic.sqlite"), logger: logger).get()
        let report: FileIdentityCheck.Report
        do {
            let sql = connection.sql()
            let integrity = try await sql.raw("PRAGMA integrity_check").all()
                .compactMap { try? $0.decode(column: "integrity_check", as: String.self) }
            guard integrity == ["ok"] else {
                throw Failure.refused("The index in the file is damaged (SQLite says: \(integrity.prefix(3).joined(separator: "; "))).")
            }
            let migrations = try await sql.raw("SELECT name FROM _fluent_migrations").all()
                .map { try $0.decode(column: "name", as: String.self) }
            guard Set(migrations) == Set(manifest.migrations) else {
                throw Failure.refused("The index in the file doesn't match its manifest.")
            }
            let unknown = Set(migrations).subtracting(knownMigrations)
            guard unknown.isEmpty else {
                throw Failure.refused("The file comes from Attic \(manifest.atticVersion), which is newer than this one (\(config.version)). Upgrade Attic on this NAS first, then restore.")
            }
            report = try await FileIdentityCheck(config: config, db: sql).run(repair: false)
            try await connection.close()
        } catch {
            try? await connection.close()
            throw error
        }

        if report.spaces > 0, report.missingSpaces.count == report.spaces {
            throw Failure.refused("None of the people's folders are in \(config.dataDisplayPath) yet. Copy the files from the old NAS first, then restore.")
        }
        if report.unwritable > 0 {
            throw Failure.refused("Attic can't write to \(report.unwritable) of the copied files and folders, so it can't mark them as its own. Give the folder to Attic's user (for example: chown -R 1026:100 \(config.dataDisplayPath)), then try again.")
        }
        if !report.isClean, !request.acceptMissing {
            throw Failure.filesMissing(manifest, report)
        }

        // Ready: replace any earlier staged restore with this one.
        let pending = self.pendingFolder(config)
        try? FileManager.default.removeItem(atPath: pending)
        let restore = Restored(serverName: manifest.serverName, bundle: request.bundlePath, at: Date(), lanURL: request.lanURL)
        try MoveBundle.encoder.encode(restore).write(to: URL(fileURLWithPath: work + "/restore.json"))
        try FileManager.default.moveItem(atPath: work, toPath: pending)
        logger.notice("A move from \(manifest.serverName) is ready. It goes in when Attic starts again.")
        return Outcome(manifest: manifest, report: report)
    }

    struct Restored: Codable, Sendable {
        var serverName: String
        var bundle: String
        var at: Date
        var lanURL: String?
    }

    /// At start-up, before the database opens: swaps a staged restore in.
    static func applyPending(config: AtticConfig, logger: Logger) throws {
        let pending = self.pendingFolder(config)
        let manager = FileManager.default
        guard manager.fileExists(atPath: pending + "/restore.json"),
              manager.fileExists(atPath: pending + "/attic.sqlite"),
              manager.fileExists(atPath: pending + "/identity.json")
        else { return }
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let kept = self.moveFolder(config) + "/replaced-\(stamp)"
        try manager.createDirectory(atPath: kept, withIntermediateDirectories: true)
        let database = config.databasePath
        for suffix in ["", "-wal", "-shm"] where manager.fileExists(atPath: database + suffix) {
            try manager.moveItem(atPath: database + suffix, toPath: kept + "/attic.sqlite" + suffix)
        }
        if manager.fileExists(atPath: config.identityPath) {
            try manager.moveItem(atPath: config.identityPath, toPath: kept + "/identity.json")
        }
        if manager.fileExists(atPath: config.helpersPath) {
            try manager.moveItem(atPath: config.helpersPath, toPath: kept + "/helpers")
        }
        try manager.moveItem(atPath: pending + "/attic.sqlite", toPath: database)
        try manager.moveItem(atPath: pending + "/identity.json", toPath: config.identityPath)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.identityPath)
        if manager.fileExists(atPath: pending + "/helpers") {
            try manager.moveItem(atPath: pending + "/helpers", toPath: config.helpersPath)
        } else {
            try manager.createDirectory(atPath: config.helpersPath, withIntermediateDirectories: true)
        }
        try? manager.removeItem(atPath: self.restoredFile(config))
        try manager.moveItem(atPath: pending + "/restore.json", toPath: self.restoredFile(config))
        _ = manager.createFile(atPath: self.repairFlag(config), contents: Data())
        try? manager.removeItem(atPath: pending)
        logger.notice("Restored the index and keys from the old NAS. What they replaced is in \(kept)")
    }

    /// At start-up, once the database is open: after a restore, or when the data folder
    /// isn't the one the index was last used with (copied to a new NAS, or put back from a
    /// backup), checks every file and writes back IDs the copy dropped. Runs before the
    /// watcher starts.
    static func afterStart(_ app: Application) async throws {
        let config = app.attic
        let manager = FileManager.default
        if let data = manager.contents(atPath: self.restoredFile(config)),
           let restored = try? MoveBundle.decoder.decode(Restored.self, from: data)
        {
            if let lan = restored.lanURL {
                _ = try await app.settings.update {
                    if $0.homeNetworkMode == .atticLocal { $0.lanURL = lan }
                }
            }
            // The move file holds the keys (sealed), in a folder people may reach over SMB:
            // now that it's in, it goes. The old NAS still has its copy.
            if restored.bundle.hasPrefix(config.dataPath + "/") {
                try? manager.removeItem(atPath: restored.bundle)
            }
            try? manager.removeItem(atPath: self.restoredFile(config))
        }
        let folder = DiskIO.stat(config.dataPath).map { String($0.inode) } ?? ""
        let known = try await app.marker(Markers.dataFolder)
        let moved = known != nil && known != folder
        if manager.fileExists(atPath: self.repairFlag(config)) || moved {
            if moved { app.logger.notice("The files folder isn't the one Attic last used (it was copied or restored). Checking every file before going on…") }
            try await self.checkFiles(app, repair: true)
            try? manager.removeItem(atPath: self.repairFlag(config))
        }
        if known != folder { try await app.setMarker(Markers.dataFolder, folder) }
    }

    @discardableResult
    static func checkFiles(_ app: Application, repair: Bool) async throws -> FileIdentityCheck.Report {
        guard let sql = app.db as? any SQLDatabase else { return FileIdentityCheck.Report() }
        let check = FileIdentityCheck(config: app.attic, db: sql, writer: app.db)
        let report = try await check.run(repair: repair) { done in app.logger.info("Checked \(done) files…") }
        app.logger.notice("File check: \(report.found) of \(report.checked) found, \(report.stamped) IDs written back, \(report.retimed) times updated, \(report.missing) missing, \(report.conflicts) conflicts.")
        try await app.setMarker(Markers.lastFileCheck, String(decoding: MoveBundle.encoder.encode(LastCheck(at: Date(), report: report)), as: UTF8.self))
        return report
    }

    struct LastCheck: Codable, Sendable {
        var at: Date
        var report: FileIdentityCheck.Report
    }

    /// The migrations this server knows: all of them have run on its own database.
    static func knownMigrations(_ app: Application) async throws -> Set<String> {
        try await Set(MoveExport.migrationNames(app.db))
    }
}
