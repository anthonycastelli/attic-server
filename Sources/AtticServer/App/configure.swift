import AtticAPI
import Fluent
import SQLKit
import FluentSQLiteDriver
import JWT
import Leaf
import Vapor

/// Sets up an application: paths, identity, database, templates and routes.
public func configure(_ app: Application, config: AtticConfig) async throws {
    app.attic = config
    app.startedAt = Date()

    if config.isTesting {
        app.identity = .ephemeral()
        try config.createDirectories()
        if config.testDatabaseOnDisk {
            DatabasePool.use(file: config.databasePath, on: app)
        } else {
            app.databases.use(.sqlite(.memory), as: .sqlite)
        }
    } else {
        if config.isDevelopment, config.runsServer {
            // The dev index is in memory, so files from the last run would be strays.
            try? FileManager.default.removeItem(atPath: config.dataPath)
            try? FileManager.default.removeItem(atPath: config.systemPath)
        }
        try config.createDirectories()
        // A restore from another NAS goes in before the keys and the index are opened.
        if !config.isDevelopment {
            try MoveRestore.applyPending(config: config, logger: app.logger)
        }
        app.identity = try ServerIdentity.loadOrCreate(at: config.identityPath)
        if config.isDevelopment {
            app.databases.use(.sqlite(.memory), as: .sqlite)
        } else {
            DatabasePool.use(file: config.databasePath, on: app)
        }
    }

    let signingKey = Data(base64Encoded: app.identity.signingKey) ?? Data()
    await app.jwt.keys.add(hmac: HMACKey(from: signingKey), digestAlgorithm: .sha256)
    // bcrypt's default cost in production; a cheap one keeps the tests fast.
    app.passwords.use(.bcrypt(cost: config.isTesting ? 4 : 12))

    app.http.server.configuration.hostname = config.httpHost
    app.http.server.configuration.port = config.httpPort
    // Chunks are 8 MB; leave room for headers and a little slack.
    app.routes.defaultMaxBodySize = "10mb"

    ContentConfiguration.global.use(encoder: AtticJSON.makeEncoder(), for: .json)
    ContentConfiguration.global.use(decoder: AtticJSON.makeDecoder(), for: .json)

    app.middleware = Middlewares()
    // Outermost first: Vapor's handler catches anything the API one doesn't turn into JSON.
    app.middleware.use(RouteLoggingMiddleware(logLevel: .debug))
    app.middleware.use(ErrorMiddleware.default(environment: app.environment))
    app.middleware.use(APIErrorMiddleware())
    app.middleware.use(HTTPSRedirectMiddleware())
    app.middleware.use(ShortLinkMiddleware())
    app.middleware.use(MoveModeMiddleware())
    app.middleware.use(RevalidateStaticFilesMiddleware())
    app.middleware.use(ImmutableAssetsMiddleware())
    // The React app's build, then the logos and icons the server also draws share pictures with.
    app.middleware.use(FileMiddleware(publicDirectory: SPA.directory(app)))
    app.middleware.use(FileMiddleware(publicDirectory: ResourcePaths.directory(app) + "Public/"))
    app.middleware.use(AuthenticateMiddleware())

    app.views.use(.leaf)
    app.leaf.cache.isEnabled = !config.isDevelopment
    app.leaf.tags["atticVersion"] = AtticVersionTag(version: config.version)
    app.directory.viewsDirectory = ResourcePaths.directory(app) + "Views/"
    app.directory.publicDirectory = ResourcePaths.directory(app) + "Public/"
    app.previewImages = PreviewImages(
        folder: config.systemPath + "/previews",
        resources: ResourcePaths.directory(app),
        tools: .find(),
    )
    app.thumbnails = Thumbnails(folder: config.thumbnailsPath, tools: .find())

    Migrations.register(on: app)
    try await app.autoMigrate()
    // Load the settings now, so no request reads them while holding a transaction.
    var settings = try await app.settings.current()
    if settings.moveHomeToHTTP(httpPort: config.httpPort) {
        _ = try await app.settings.update { _ = $0.moveHomeToHTTP(httpPort: config.httpPort) }
        app.logger.notice("The home address is now \(settings.lanURL ?? ""), so browsers don't warn about a certificate")
    }
    if (!config.isTesting && !config.isDevelopment) || config.testDatabaseOnDisk {
        try await app.db.enableWAL()
    }
    try await MoveExport.restore(app)
    if config.runsServer, !config.isTesting, !config.isDevelopment {
        // After a move or a restore from backup: every file checked before the watcher runs.
        try await MoveRestore.afterStart(app)
    }

    if config.runsServer {
        app.lifecycle.use(HelpersLifecycle())
        app.lifecycle.use(BackgroundLifecycle())
        // The dev seed finishes setup, so it goes before the setup token is printed.
        if config.isDevelopment { app.lifecycle.use(DevSeedLifecycle()) }
        app.lifecycle.use(SetupLifecycle())
        app.lifecycle.use(TunnelRulesLifecycle())
        app.lifecycle.use(BonjourLifecycle())
    }
    Commands.register(on: app)
    try routes(app)
}

enum DatabasePool {
    /// Opens the index twice: once for requests, once for background work (folder scans,
    /// nightly jobs, moves). The store used one connection for everything, so a long scan
    /// held it while requests queued, and they failed after the pool's 10-second wait. With
    /// a connection each, WAL lets requests read while background work writes.
    static func use(file path: String, on app: Application) {
        app.databases.use(.sqlite(.file(path)), as: .sqlite, isDefault: true)
        app.databases.use(.sqlite(.file(path)), as: .background, isDefault: false)
    }
}

extension DatabaseID {
    static let background = DatabaseID(string: "background")
}

extension Database {
    /// A transaction that takes SQLite's write lock before anything else. A plain one only
    /// asks for it at its first write, and if another connection wrote since its first
    /// read, SQLite refuses it at once ("database is locked") instead of waiting. A no-op
    /// write first makes it wait its turn, like `BEGIN IMMEDIATE`, which Fluent can't send.
    func writeTransaction<T: Sendable>(_ body: @escaping @Sendable (any Database) async throws -> T) async throws -> T {
        try await self.transaction { db in
            if let sql = db as? any SQLDatabase {
                try await sql.raw("DELETE FROM upload_sessions WHERE 0").run()
            }
            return try await body(db)
        }
    }

    /// WAL keeps reads fast while the watcher and uploads write.
    func enableWAL() async throws {
        guard let sql = self as? any SQLDatabase else { return }
        try await sql.raw("PRAGMA journal_mode=WAL").run()
        try await sql.raw("PRAGMA synchronous=NORMAL").run()
    }
}

enum ResourcePaths {
    /// `Resources/` beside the package when run from source, or `ATTIC_RESOURCES` in the image.
    static func directory(_ app: Application) -> String {
        if let path = ProcessInfo.processInfo.environment["ATTIC_RESOURCES"] {
            return path.hasSuffix("/") ? path : path + "/"
        }
        return app.directory.workingDirectory + "Resources/"
    }
}

/// Static files (the script, styles and logos) carry no version in their address, so
/// browsers must check back each time, or they keep running an old script after an update.
/// The check is a cheap ETag round trip.
struct RevalidateStaticFilesMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        if response.headers[.cacheControl].isEmpty, response.headers[.eTag].first != nil {
            response.headers.replaceOrAdd(name: .cacheControl, value: "no-cache")
        }
        return response
    }
}

/// `#atticVersion()`: the running version, for page footers that every template shares.
struct AtticVersionTag: LeafTag {
    let version: String

    func render(_ ctx: LeafContext) throws -> LeafData {
        .string(self.version)
    }
}
