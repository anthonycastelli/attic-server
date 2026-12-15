import Vapor

/// `web/setup/restore`: a fresh install becomes the server from the old NAS, from the move
/// file Server › Move made there. Only during setup, from home, after the setup token.
extension SetupWebAPIController {
    struct RestoreView: Encodable {
        var bundles: [MoveRestore.Found]
        var selected: String?
        var dataFolder: String
        var moveFolder: String
        var localName: String
        var check: Check?
        /// Some files weren't found: the page asks before restoring anyway.
        var needsConfirm = false
        /// Restored: Attic is restarting as the old server.
        var done = false
        var restoredName: String?
        var restoredCounts: MoveBundle.Manifest.Counts?
        var oldLocalName: String?
    }

    /// What the file check found, as the restore page shows it.
    struct Check: Encodable {
        var checked: Int
        var found: Int
        var stamped: Int
        var versionsChecked: Int
        var versionsMissing: Int
        var missingExamples: [String]
        var missingSpaces: [String]

        init(_ report: FileIdentityCheck.Report) {
            self.checked = report.checked
            self.found = report.found
            self.stamped = report.stamped
            self.versionsChecked = report.versionsChecked
            self.versionsMissing = report.versionsMissing
            self.missingExamples = report.missingExamples
            self.missingSpaces = report.missingSpaces
        }
    }

    struct RestoreFields: Content {
        var bundle: String?
        var passphrase: String?
        var localName: String?
        var stopped: Bool?
        var acceptMissing: Bool?
    }

    func restoreView(_ req: Request, selected: String? = nil) -> RestoreView {
        let config = req.attic
        let bundles = MoveRestore.findBundles(config)
        return RestoreView(
            bundles: bundles,
            selected: selected ?? bundles.first(where: { $0.problem == nil })?.path,
            dataFolder: config.dataDisplayPath,
            moveFolder: config.displayPath(MoveExport.folder(config)),
            localName: SetupLifecycle.localName(),
        )
    }

    /// The restore page: the unlock step's rail, its own heading.
    func restorePage(_ req: Request, view: RestoreView, reason: String? = nil) async throws -> StepPage {
        var page = try await self.page(req, step: "unlock")
        page.unlock = nil
        page.step = "restore"
        page.number = 0
        page.name = "Restore"
        page.heading = view.done ? "Restoring \(view.restoredName ?? "Attic")" : "Restore from another NAS"
        page.lede = view.done
            ? "Attic is restarting as the server from your old NAS. This page reloads when it's back."
            : "Make this NAS the Attic from your old one, with its people, devices, two-factor, share links and history."
        page.restore = view
        page.reason = reason
        return page
    }

    @Sendable
    func showRestore(req: Request) async throws -> Response {
        try await SetupController.guardAccess(req)
        return try Self.json(await self.restorePage(req, view: self.restoreView(req)))
    }

    /// Answers the restore page again with what went wrong, as 400, so the page can show
    /// the files check and ask before restoring anyway.
    @Sendable
    func submitRestore(req: Request) async throws -> Response {
        try await SetupController.guardAccess(req)
        let fields = try req.content.decode(RestoreFields.self)
        var view = self.restoreView(req, selected: fields.bundle)
        if let name = fields.localName?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty { view.localName = name }
        func refuse(_ reason: String) async throws -> Response {
            try Self.json(await self.restorePage(req, view: view, reason: reason), status: .badRequest)
        }
        // Only a file the page listed: never a path typed into the form.
        guard let bundle = view.bundles.first(where: { $0.path == fields.bundle && $0.problem == nil }) else {
            return try await refuse("Choose a move file.")
        }
        guard fields.stopped == true else {
            return try await refuse("Stop Attic on the old NAS first (sudo docker stop attic), then tick the box.")
        }
        guard SetupController.isLocalName(view.localName) else {
            return try await refuse("Enter this NAS's name on the network, ending in .local, like nas.local.")
        }
        let settings = try await req.settings.current()
        let lanURL = ServerSettings.homeHTTPURL(host: view.localName, port: SetupController.homeHTTPPort(req: req, settings: settings))

        let request = MoveRestore.Request(
            bundlePath: bundle.path, passphrase: fields.passphrase ?? "", lanURL: lanURL,
            acceptMissing: fields.acceptMissing == true,
        )
        let limiter = req.application.linkPasswordLimiter
        let key = "restore:\(req.clientIP)"
        try await limiter.check(key)
        let outcome: MoveRestore.Outcome
        do {
            outcome = try await MoveRestore.stage(
                request, config: req.attic, knownMigrations: MoveRestore.knownMigrations(req.application), logger: req.logger,
            )
        } catch let failure as MoveRestore.Failure {
            switch failure {
            case let .filesMissing(manifest, report):
                view.check = Check(report)
                view.needsConfirm = true
                view.restoredName = manifest.serverName
                view.oldLocalName = manifest.localName
                return try await refuse(failure.description + " Copy them first and try again, or restore anyway: Attic then forgets the missing ones, with their links and history.")
            case .refused:
                if failure.description == MoveError.wrongPassphrase.description { await limiter.recordFailure(key) }
                return try await refuse(failure.description)
            }
        }
        view.done = true
        view.restoredName = outcome.manifest.serverName
        view.restoredCounts = outcome.manifest.counts
        view.oldLocalName = outcome.manifest.localName
        view.check = Check(outcome.report)
        let response = try Self.json(await self.restorePage(req, view: view))
        // Docker starts Attic again (restart: unless-stopped), and the restore goes in first.
        if !req.attic.isTesting, !req.attic.isDevelopment {
            let app = req.application
            Task {
                try? await Task.sleep(for: .seconds(2))
                app.logger.notice("Restarting to finish the restore from \(outcome.manifest.serverName)")
                app.running?.stop()
            }
        }
        return response
    }
}
