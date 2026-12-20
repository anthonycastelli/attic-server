import AtticAPI
import Vapor

/// Server › Update: the running version, the newest release and its notes, and installing
/// it in place through `DockerUpdater` when Docker's socket is shared with Attic.
extension AdminWebAPIController {
    struct UpdatePage: Encodable {
        var currentVersion: String
        /// The newest release GitHub has, whether or not it's newer.
        var latest: Latest?
        var updateAvailable: Bool
        /// False when `ATTIC_UPDATE_CHECK` turned checking off.
        var checksEnabled: Bool
        var checkedAt: Date?
        var checkError: String?
        var installer: DockerUpdater.Availability
        /// The update in progress, or how the last one went.
        var run: DockerUpdater.Run?
        /// What to run over SSH instead.
        var command: String
        var docsURL: String

        struct Latest: Encodable {
            var version: String
            var url: URL?
            var publishedAt: Date?
            /// The release notes as sanitised HTML.
            var notesHTML: String?
        }
    }

    struct InstallUpdateBody: Content {
        var version: String
    }

    static func updatePage(_ app: Application) async -> UpdatePage {
        let updates = app.serverUpdates
        let latest = await updates.latest
        let current = app.attic.version
        return await UpdatePage(
            currentVersion: current,
            latest: latest.map { UpdatePage.Latest(version: $0.version, url: $0.url, publishedAt: $0.publishedAt, notesHTML: $0.notes.map(MarkdownHTML.render)) },
            updateAvailable: latest.map { ReleaseVersion.isNewer($0.version, than: current) } ?? false,
            checksEnabled: updates.isEnabled,
            checkedAt: updates.checkedAt,
            checkError: updates.lastError,
            installer: app.dockerUpdater.availability(app),
            run: app.dockerUpdater.run(app),
            command: "curl -fsSL https://raw.githubusercontent.com/\(updates.repository)/main/deploy/upgrade.sh -o attic-upgrade.sh && sudo sh attic-upgrade.sh",
            docsURL: "https://github.com/\(updates.repository)/blob/main/docs/upgrade.md",
        )
    }

    @Sendable
    func update(req: Request) async throws -> Response {
        _ = try await Self.requireAdmin(req)
        return try Self.json(await Self.updatePage(req.application))
    }

    /// Asks GitHub again now.
    @Sendable
    func checkForUpdate(req: Request) async throws -> Response {
        _ = try await Self.requireAdmin(req)
        let app = req.application
        await app.serverUpdates.check(app)
        return try Self.json(await Self.updatePage(app))
    }

    /// Installs the newest release. Only the version the server itself found on GitHub,
    /// so the page can't be used to install an arbitrary image or go back in time.
    @Sendable
    func installUpdate(req: Request) async throws -> Response {
        let (context, _) = try await Self.requireAdmin(req)
        let body = try req.content.decode(InstallUpdateBody.self)
        let app = req.application
        guard let latest = await app.serverUpdates.latest, latest.version == body.version else {
            throw AtticError(.badRequest, "\(body.version) isn't the newest release. Check for updates and try again.")
        }
        guard ReleaseVersion.isNewer(latest.version, than: app.attic.version) else {
            throw AtticError(.badRequest, "Attic is already on \(app.attic.version).")
        }
        guard !app.moveMode.isMoving else {
            throw AtticError(.badRequest, "Attic is moving to another computer. Finish or cancel the move first.")
        }
        req.logger.notice("\(context.user.username) is updating Attic to \(latest.version)")
        try await app.dockerUpdater.install(version: latest.version, app: app)
        return try Self.json(await Self.updatePage(app), status: .accepted)
    }
}
