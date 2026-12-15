import Fluent
import Foundation
import NIOConcurrencyHelpers
import SQLKit
import Vapor

/// Moving Attic to another NAS, the old NAS's half: a consistent copy of the index and
/// keys in a sealed `.atticmove` file, and a read-only mode from that moment on, so
/// nothing changes that the copy would miss.
enum MoveExport {
    struct State: Codable, Equatable, Sendable {
        var startedAt: Date
        /// The file written, inside the data folder so a copy of the folder brings it along.
        var bundlePath: String
    }

    /// The folder for move files, inside Attic's hidden folder next to versions and trash.
    static func folder(_ config: AtticConfig) -> String { config.internalPath + "/move" }

    /// Makes the file, then keeps Attic read-only until the move is cancelled. Throws (and
    /// leaves Attic as it was) if anything fails.
    @discardableResult
    static func prepare(_ app: Application, passphrase: String, cheapKey: Bool = false) async throws -> State {
        guard passphrase.count >= MoveBundle.minimumPassphraseLength else {
            throw MoveError.refused("Choose a passphrase of at least \(MoveBundle.minimumPassphraseLength) characters.")
        }
        let config = app.attic
        let wasMoving = app.moveMode.state
        // Stop changes first, then copy: anything after this point is refused.
        app.moveMode.begin(State(startedAt: Date(), bundlePath: ""))
        do {
            let folder = Self.folder(config)
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let work = config.systemPath + "/move/export-\(UUID().uuidString)"
            try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: work) }

            // The store's lock waits out a write in progress; VACUUM INTO copies one
            // consistent snapshot even while the watcher reads.
            let snapshot = work + "/attic.sqlite"
            try await app.store.exclusive {
                guard let sql = app.store.backgroundDatabase as? any SQLDatabase else { throw MoveError.refused("Moving needs SQLite.") }
                try await sql.raw("VACUUM INTO \(literal: snapshot)").run()
            }

            let settings = try await app.settings.current()
            let identity = work + "/identity.json"
            try JSONEncoder().encode(app.identity).write(to: URL(fileURLWithPath: identity))

            var files: [(name: String, path: String)] = [("identity.json", identity), ("attic.sqlite", snapshot)]
            files += Self.helperFiles(config)

            let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
            let destination = folder + "/attic-\(stamp).\(MoveBundle.fileExtension)"
            let manifest = try await MoveBundle.Manifest(
                serverID: app.identity.serverID,
                serverName: settings.name,
                atticVersion: config.version,
                createdAt: Date(),
                migrations: Self.migrationNames(app.db),
                counts: Self.counts(app.db),
                lanURL: settings.lanURL,
                remoteURL: settings.remoteURL,
                homeNetworkMode: settings.homeNetworkMode.rawValue,
                localName: settings.homeNetworkMode == .atticLocal ? settings.lanBaseURL?.host() : nil,
                entries: [],
            )
            let header = MoveBundle.Header(
                serverName: settings.name, createdAt: manifest.createdAt, atticVersion: config.version,
                kdf: .fresh(cheap: cheapKey),
            )
            try MoveBundle.write(to: destination, passphrase: passphrase, header: header, manifest: manifest, files: files)

            // Older move files are no use any more, and each holds the keys.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                where name.hasSuffix("." + MoveBundle.fileExtension) && folder + "/" + name != destination
            {
                try? FileManager.default.removeItem(atPath: folder + "/" + name)
            }
            let state = State(startedAt: manifest.createdAt, bundlePath: destination)
            app.moveMode.begin(state)
            try await app.setMarker(Markers.moveStarted, String(decoding: MoveBundle.encoder.encode(state), as: UTF8.self))
            app.logger.notice("Attic is read-only while it moves to another NAS. The move file is \(destination)")
            return state
        } catch {
            if let wasMoving { app.moveMode.begin(wasMoving) } else { app.moveMode.end() }
            throw error
        }
    }

    /// Back to normal on this NAS: writable again, and the move file deleted.
    static func cancel(_ app: Application) async throws {
        if let state = app.moveMode.state, !state.bundlePath.isEmpty {
            try? FileManager.default.removeItem(atPath: state.bundlePath)
        }
        app.moveMode.end()
        try await MarkerRecord.find(Markers.moveStarted, on: app.db)?.delete(on: app.db)
        app.logger.notice("The move was cancelled. Attic accepts changes again.")
    }

    /// Picks up a move in progress after a restart.
    static func restore(_ app: Application) async throws {
        guard let raw = try await app.marker(Markers.moveStarted),
              let state = try? MoveBundle.decoder.decode(State.self, from: Data(raw.utf8))
        else { return }
        app.moveMode.begin(state)
    }

    /// Caddy's certificates (the apps pin its authority) and Tailscale's machine key.
    /// Sockets, logs and the Caddyfile, which Attic writes again, stay behind.
    static func helperFiles(_ config: AtticConfig) -> [(name: String, path: String)] {
        let root = config.helpersPath
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        var files: [(String, String)] = []
        while let relative = walker.nextObject() as? String {
            let path = root + "/" + relative
            guard let stat = DiskIO.stat(path), stat.isRegular else { continue }
            let name = (relative as NSString).lastPathComponent
            if name.hasSuffix(".sock") || name.hasSuffix(".log") || name.hasSuffix(".pid") || name == "Caddyfile" { continue }
            files.append(("helpers/" + relative, path))
        }
        return files.sorted { $0.0 < $1.0 }
    }

    static func migrationNames(_ db: any Database) async throws -> [String] {
        guard let sql = db as? any SQLDatabase else { return [] }
        return try await sql.raw("SELECT name FROM _fluent_migrations ORDER BY batch, name").all()
            .map { try $0.decode(column: "name", as: String.self) }
    }

    static func counts(_ db: any Database) async throws -> MoveBundle.Manifest.Counts {
        var counts = MoveBundle.Manifest.Counts()
        counts.people = try await UserRecord.query(on: db).count()
        counts.devices = try await DeviceRecord.query(on: db).filter(\.$revokedAt == nil).count()
        counts.files = try await ItemRecord.query(on: db).filter(\.$deletedAt == nil).filter(\.$kind == .file).count()
        counts.folders = try await ItemRecord.query(on: db).filter(\.$deletedAt == nil).filter(\.$kind == .folder).count()
        counts.bytes = try await ItemRecord.query(on: db).filter(\.$deletedAt == nil).sum(\.$size) ?? 0
        counts.versions = try await VersionRecord.query(on: db).count()
        counts.shareLinks = try await ShareLinkRecord.query(on: db).filter(\.$revokedAt == nil).count()
        return counts
    }
}

/// Whether Attic is mid-move. Kept in memory so every request can ask cheaply; the
/// database marker carries it over a restart.
final class MoveMode: Sendable {
    private let lock = NIOLockedValueBox<MoveExport.State?>(nil)

    var state: MoveExport.State? { self.lock.withLockedValue { $0 } }
    var isMoving: Bool { self.state != nil }

    func begin(_ state: MoveExport.State) { self.lock.withLockedValue { $0 = state } }
    func end() { self.lock.withLockedValue { $0 = nil } }
}

extension Application {
    private struct MoveModeKey: StorageKey {
        typealias Value = MoveMode
    }

    var moveMode: MoveMode {
        if let mode = self.storage[MoveModeKey.self] { return mode }
        let mode = MoveMode()
        self.storage[MoveModeKey.self] = mode
        return mode
    }
}

/// While moving, refuses every request that would change something, so the move file
/// stays the whole story. Reading, downloading and signing in to the web pages still
/// work, and so does the admin's move page, to cancel. Refreshing a device's token is
/// refused too: the device keeps the token the move file knows, and the new NAS takes it.
struct MoveModeMiddleware: AsyncMiddleware {
    static let allowed: [String] = [
        "/api/v1/web/admin/move", "/server/move",
        // Signing in and out of the web app (and with a passkey, under /login).
        "/api/v1/web/login", "/api/v1/web/logout", "/login",
        "/api/v1/web/setup", "/setup",
    ]

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard request.application.moveMode.isMoving,
              ![.GET, .HEAD, .OPTIONS].contains(request.method),
              !Self.allowed.contains(where: { request.url.path == $0 || request.url.path.hasPrefix($0 + "/") })
        else {
            return try await next.respond(to: request)
        }
        throw Abort(.serviceUnavailable, reason: "Attic is moving to another NAS, so it can't take changes right now. Your files are safe; try again once the move is done.")
    }
}

extension Markers {
    static let moveStarted = "move.started"
    static let dataFolder = "move.data-folder"
    static let lastFileCheck = "move.last-check"
}
