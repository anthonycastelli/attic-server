import AtticAPI
import Fluent
import FluentSQLiteDriver
import Leaf
import Vapor

/// Sets up an application: paths, identity, database, templates and routes.
public func configure(_ app: Application, config: AtticConfig) async throws {
    app.attic = config
    app.startedAt = Date()

    if config.isTesting {
        app.identity = .ephemeral()
        app.databases.use(.sqlite(.memory), as: .sqlite)
    } else {
        try config.createDirectories()
        app.identity = try ServerIdentity.loadOrCreate(at: config.identityPath)
        if config.isDevelopment {
            app.databases.use(.sqlite(.memory), as: .sqlite)
        } else {
            app.databases.use(.sqlite(.file(config.databasePath)), as: .sqlite)
        }
    }

    app.http.server.configuration.hostname = config.httpHost
    app.http.server.configuration.port = config.httpPort
    // Chunks are 8 MB; leave room for headers and a little slack.
    app.routes.defaultMaxBodySize = "10mb"

    ContentConfiguration.global.use(encoder: AtticJSON.makeEncoder(), for: .json)
    ContentConfiguration.global.use(decoder: AtticJSON.makeDecoder(), for: .json)

    app.middleware = Middlewares()
    app.middleware.use(RouteLoggingMiddleware(logLevel: .debug))
    app.middleware.use(APIErrorMiddleware())
    app.middleware.use(ErrorMiddleware.default(environment: app.environment))

    app.views.use(.leaf)
    app.leaf.cache.isEnabled = !config.isDevelopment
    app.directory.viewsDirectory = ResourcePaths.directory(app) + "Views/"
    app.directory.publicDirectory = ResourcePaths.directory(app) + "Public/"

    Migrations.register(on: app)
    try await app.autoMigrate()
    if !config.isTesting, !config.isDevelopment {
        try await app.db.enableWAL()
    }

    app.lifecycle.use(HelpersLifecycle())
    try routes(app)
}

extension Database {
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
