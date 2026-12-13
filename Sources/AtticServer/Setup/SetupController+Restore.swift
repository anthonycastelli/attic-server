import Vapor

/// `/setup/restore`: a fresh install becomes the server from the old NAS, from the move
/// file Server › Move made there. Only during setup, from home, after the setup token.
extension SetupController {
    struct RestoreView: Encodable {
        var bundles: [MoveRestore.Found]
        var selected: String?
        var dataFolder: String
        var moveFolder: String
        var localName: String
        var showsLocalName: Bool
        var check: AdminWebController.CheckView?
        var needsConfirm = false
        var done = false
        var restoredName: String?
        var restoredCounts: MoveBundle.Manifest.Counts?
        var oldLocalName: String?
    }

    struct RestoreFields: Content {
        var bundle: String?
        var passphrase: String?
        var localName: String?
        var stopped: String?
        var acceptMissing: String?
    }

    func restoreContext(_ req: Request, view: RestoreView, error: String? = nil) async throws -> Context {
        var context = try await self.context(req, step: "unlock", error: error)
        context.step = "restore"
        context.title = "Restore – Attic setup"
        context.heading = view.done ? "Restoring \(view.restoredName ?? "Attic")" : "Restore from another NAS"
        context.lede = view.done
            ? "Attic is restarting as the server from your old NAS. This page reloads when it's back."
            : "Make this NAS the Attic from your old one, with its people, devices, two-factor, share links and history."
        context.restore = view
        return context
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
            showsLocalName: true,
        )
    }

    @Sendable
    func showRestore(req: Request) async throws -> Response {
        try await self.guardAccess(req, step: "restore")
        return try await self.renderRestore(req, view: self.restoreView(req))
    }

    func renderRestore(_ req: Request, view: RestoreView, error: String? = nil, status: HTTPStatus = .ok) async throws -> Response {
        let context = try await self.restoreContext(req, view: view, error: error)
        let response: Response = try await req.view.render("setup", context).encodeResponse(status: status, for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    @Sendable
    func submitRestore(req: Request) async throws -> Response {
        try await self.guardAccess(req, step: "restore")
        let fields = try req.content.decode(RestoreFields.self)
        var view = self.restoreView(req, selected: fields.bundle)
        if let name = fields.localName?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty { view.localName = name }
        func refuse(_ reason: String) async throws -> Response {
            try await self.renderRestore(req, view: view, error: reason, status: .badRequest)
        }
        // Only a file the page listed: never a path typed into the form.
        guard let bundle = view.bundles.first(where: { $0.path == fields.bundle && $0.problem == nil }) else {
            return try await refuse("Choose a move file.")
        }
        guard fields.stopped != nil else {
            return try await refuse("Stop Attic on the old NAS first (sudo docker stop attic), then tick the box.")
        }
        let name = view.localName
        guard name.hasSuffix(".local"), name.count > 6, name.dropLast(6).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            return try await refuse("Enter this NAS's name on the network, ending in .local, like nas.local.")
        }
        let settings = try await req.settings.current()
        let lanURL = ServerSettings.homeHTTPURL(host: name, port: Self.homeHTTPPort(req: req, settings: settings))

        let request = MoveRestore.Request(
            bundlePath: bundle.path, passphrase: fields.passphrase ?? "", lanURL: lanURL,
            acceptMissing: fields.acceptMissing != nil,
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
                view.check = AdminWebController.CheckView(at: Date(), report: report)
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
        view.check = AdminWebController.CheckView(at: Date(), report: outcome.report)
        let response = try await self.renderRestore(req, view: view)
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
