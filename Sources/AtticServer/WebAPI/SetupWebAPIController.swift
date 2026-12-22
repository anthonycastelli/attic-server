import AtticAPI
import Fluent
import Vapor

/// The web app's setup wizard and restoring from a backup or a move.
///
/// Registered under `/api/v1`; everything is under `web/setup`. Every route checks
/// `SetupController.guardAccess`: only during setup, only from home, only past the setup
/// token (except unlocking itself), and changes only with `X-Attic-Web`.
///
/// - `GET  web/setup/:step`: what a step's page shows (`StepPage`)
/// - `POST web/setup/:step`: saves a step and answers `{ next }`, the page to go to
/// - `POST web/setup/handoff`: redeems a `?handoff=` ticket on the HTTPS address
/// - `GET/POST web/setup/restore`: restoring a move file from another NAS
struct SetupWebAPIController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let setup = routes.grouped("web", "setup")
        setup.post("handoff", use: self.handoff)
        setup.get("restore", use: self.showRestore)
        setup.post("restore", use: self.submitRestore)
        setup.get(":step", use: self.show)
        setup.post(":step", use: self.submit)
    }

    /// Open Graph tags put into the app's page for addresses that need them before any
    /// script runs. Checked in order; the first that answers wins.
    static let headProviders: [SPA.HeadProvider] = []

    // MARK: Pages

    struct StepLink: Content {
        var id: String
        var name: String
        var number: Int
        /// `current`, `done` or `todo`.
        var state: String
    }

    /// One page of the wizard: the rail, the heading, and what this step shows. Only the
    /// step's own part is filled in. Secrets (passwords, tokens, keys) are never in it,
    /// except the new owner's two-factor key, which the page is there to show.
    struct StepPage: Encodable {
        var step: String
        /// 1-based; 0 for the restore page, which isn't one of the steps.
        var number: Int
        var total = SetupController.steps.count
        var name: String
        var heading: String
        var lede: String
        var serverName: String
        var version: String
        var steps: [StepLink]
        var unlock: Unlock?
        var systemCheck: SystemCheck.Report?
        var storage: Storage?
        var network: Network?
        var owner: Owner?
        var features: Features?
        var invite: InviteStep?
        var complete: Complete?
        var restore: RestoreView?
        /// Why the last change was refused, on a restore page sent back with the reason.
        var reason: String?
    }

    struct Unlock: Encodable {
        var name: String
        var timeZones: [String]
        var selectedZone: String
        /// True until someone picks a zone, so the page can suggest the browser's own.
        var suggestsZone: Bool
    }

    struct Storage: Encodable {
        var folders: [SetupController.Folder]
        var versions: Int
        var trashDays: Int
        /// Empty for no limit.
        var quotaGB: String
    }

    struct Network: Encodable {
        var mode: String
        var events: [CloudflareProvisioner.Event]
        /// Set once a tunnel or tailnet is on, to say where the apps reach Attic away.
        var remoteResult: String?
        /// Where the wizard continues once a domain's HTTPS is on, when this page is still
        /// plain HTTP.
        var httpsHandoff: String?
        var httpsAddress: String?
        /// The plain-HTTP address browsers use at home with the server's own name.
        var homeHTTPAddress: String
        var lanAddress: String?
        var localName: String
        var port: HTTPSPort.Suggestion
        /// What's saved, for the form to start from: saving the step again with "Home only"
        /// chosen would take the tunnel down.
        var homeHost: String?
        var homeProxyURL: String?
        var remoteMode: String
        var remoteHost: String?
        var remoteProxyURL: String?
    }

    struct Owner: Encodable {
        var ownerExists: Bool
        /// The new key, sent back with the form; only someone past the setup token sees it.
        var totpSecret: String?
        /// The key in groups of four, to read or type.
        var totpKey: String?
        var totpURL: String?
        var totpQR: String?
    }

    struct Features: Encodable {
        var links: Bool
        var linkDays: Int
        var mcp: Bool
    }

    struct InviteStep: Encodable {
        var invites: [SetupController.Invite]
    }

    struct Complete: Encodable {
        var endpoints: [Endpoint]
    }

    struct Endpoint: Encodable {
        var label: String
        var value: String
    }

    static func json(_ value: some Encodable, status: HTTPStatus = .ok) throws -> Response {
        let response = Response(status: status)
        try response.content.encode(value, as: .json)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    /// The page for `id`, with its rail.
    func page(_ req: Request, step id: String) async throws -> StepPage {
        guard let index = SetupController.steps.firstIndex(where: { $0.id == id }) else { throw Abort(.notFound) }
        let step = SetupController.steps[index]
        let settings = try await req.settings.current()
        let done = Set(settings.setupStepsDone)
        var page = StepPage(
            step: step.id, number: index + 1, name: step.name, heading: step.heading, lede: step.lede,
            serverName: settings.name, version: req.attic.version,
            steps: SetupController.steps.enumerated().map { offset, item in
                StepLink(id: item.id, name: item.name, number: offset + 1,
                         state: item.id == id ? "current" : done.contains(item.id) ? "done" : "todo")
            },
        )
        switch id {
        case "unlock":
            let (zones, selected) = SetupController.timeZones(saved: settings.timeZone)
            page.unlock = Unlock(name: settings.name, timeZones: zones, selectedZone: selected,
                                 suggestsZone: settings.timeZone == ServerSettings().timeZone)
        case "system-check":
            let report = await SystemCheck.run(config: req.attic, helpers: req.application.helpers.states())
            page.systemCheck = report
            page.lede = report.summary
        case "storage":
            let config = req.attic
            page.lede = "Files live as ordinary files in \(config.dataDisplayPath), so the NAS's own tools and backups keep working."
            page.storage = Storage(
                folders: [
                    SetupController.Folder(name: "Files", path: config.dataDisplayPath, holds: "Everyone's files, in users and shared"),
                    SetupController.Folder(name: "System", path: config.systemDisplayPath, holds: "The index, version history and backups"),
                ],
                versions: settings.versionsToKeep, trashDays: settings.trashDays,
                quotaGB: settings.defaultQuotaBytes.map(AdminWebAPIController.gbString) ?? "",
            )
        case "home-network":
            page.network = try await self.network(req, settings: settings)
        case "owner-account":
            let exists = try await UserRecord.query(on: req.db).filter(\.$role == .owner).first() != nil
            var owner = Owner(ownerExists: exists)
            if !exists {
                let secret = TOTP.makeSecret()
                let url = TOTP.provisioningURL(secret: secret, account: "owner", issuer: "Attic \(settings.name)")
                owner.totpSecret = secret
                owner.totpKey = secret.chunked(4)
                owner.totpURL = url
                owner.totpQR = QRCode(url)?.dataURL()
            }
            page.owner = owner
        case "features":
            page.features = Features(links: settings.publicLinksEnabled, linkDays: settings.defaultLinkExpiryDays, mcp: settings.mcpEnabled)
        case "invite":
            page.invite = InviteStep(invites: await req.application.setupEvents.invites())
        case "complete":
            let users = try await UserRecord.query(on: req.db).count()
            page.lede = "Setup is done. \(users) \(users == 1 ? "account is" : "accounts are") ready."
            var endpoints = [Endpoint(label: "At home", value: settings.lanURL ?? "Not set")]
            endpoints.append(Endpoint(label: "Away from home", value: settings.remoteURL ?? "Home only"))
            endpoints.append(Endpoint(label: "Share links", value: settings.publicLinksEnabled ? "On" : "Off"))
            let mcp = settings.mcpEnabled ? "\(settings.publicBaseURL?.absoluteString ?? "")/mcp" : "Off"
            endpoints.append(Endpoint(label: "MCP for assistants", value: mcp))
            page.complete = Complete(endpoints: endpoints)
        default:
            break
        }
        return page
    }

    func network(_ req: Request, settings: ServerSettings) async throws -> Network {
        let events = await req.application.setupEvents.all()
        var remoteResult: String?
        if !events.isEmpty, let remote = settings.remoteURL {
            remoteResult = settings.cloudflare != nil
                ? "Attic created a Cloudflare tunnel. Away from home, apps reach it at \(remote)."
                : "Away from home, apps reach Attic at \(remote)."
        }
        var httpsAddress: String?
        var httpsHandoff: String?
        if settings.setupStepsDone.contains("home-network"), !Web.isHTTPS(req),
           let lan = settings.lanURL, lan.hasPrefix("https://") {
            httpsAddress = lan
            httpsHandoff = lan + "/setup/owner-account?handoff=" + (await req.application.setupToken.issueHandoff())
        }
        let localName = settings.homeNetworkMode == .atticLocal
            ? (settings.lanBaseURL?.host() ?? SetupLifecycle.localName())
            : SetupLifecycle.localName()
        let port = await HTTPSPort.suggestion(
            config: req.attic, settings: settings,
            isInUse: { await HTTPSPort.isListening(port: $0, on: req.eventLoop) },
        )
        let remoteMode = RemoteAccess.mode(of: settings)
        return Network(
            mode: settings.homeNetworkMode.rawValue, events: events, remoteResult: remoteResult,
            httpsHandoff: httpsHandoff, httpsAddress: httpsAddress,
            homeHTTPAddress: ServerSettings.homeHTTPURL(host: localName, port: SetupController.homeHTTPPort(req: req, settings: settings)),
            lanAddress: SetupLifecycle.lanAddress(), localName: localName, port: port,
            homeHost: settings.homeNetworkMode == .domain ? settings.lanBaseURL?.host() : nil,
            homeProxyURL: settings.homeNetworkMode == .ownProxy ? settings.lanURL : nil,
            remoteMode: remoteMode.rawValue,
            remoteHost: remoteMode == .ownProxy ? nil : settings.remoteBaseURL?.host(),
            remoteProxyURL: remoteMode == .ownProxy ? settings.remoteURL : nil,
        )
    }

    @Sendable
    func show(req: Request) async throws -> Response {
        let step = req.parameters.get("step") ?? "unlock"
        guard SetupController.steps.contains(where: { $0.id == step }) else { throw Abort(.notFound) }
        try await SetupController.guardAccess(req, unlocked: step != "unlock")
        return try Self.json(await self.page(req, step: step))
    }

    struct Handoff: Content {
        var ticket: String
    }

    /// Arriving on the HTTPS address from the plain-HTTP one (`?handoff=`): unlocks the
    /// wizard here too, once per ticket.
    @Sendable
    func handoff(req: Request) async throws -> Response {
        try await SetupController.guardAccess(req, unlocked: false)
        let body = try req.content.decode(Handoff.self)
        guard await req.application.setupToken.takeHandoff(body.ticket), let token = await req.application.setupToken.token else {
            throw AtticError(.notAuthenticated, "That link has expired. Unlock setup with the setup token.")
        }
        let response = Response(status: .noContent)
        response.cookies[SetupController.cookieName] = SetupController.unlockCookie(req, token: token, sameSite: .lax)
        return response
    }

    // MARK: Saving a step

    /// Where the wizard goes after a step: the next page, or this one again to show what it did.
    struct Moved: Content {
        var next: String
    }

    /// Every step's fields; each step reads its own.
    struct Fields: Content {
        var token: String?
        var name: String?
        var timeZone: String?
        var restore: Bool?
        var quotaGB: String?
        var versions: Int?
        var trashDays: Int?
        var mode: String?
        var localName: String?
        var hostname: String?
        var port: Int?
        var proxyURL: String?
        var remoteMode: String?
        var apiToken: String?
        var publicHostname: String?
        var authKey: String?
        var tailnetName: String?
        var remoteProxyURL: String?
        var displayName: String?
        var username: String?
        var email: String?
        var password: String?
        var code: String?
        var totpSecret: String?
        var skip: Bool?
        var smtpHost: String?
        var smtpPort: Int?
        var smtpUser: String?
        var smtpPassword: String?
        var smtpFrom: String?
        var links: Bool?
        var linkDays: Int?
        var mcp: Bool?
        var people: String?
    }

    @Sendable
    func submit(req: Request) async throws -> Response {
        let step = req.parameters.get("step") ?? "unlock"
        guard SetupController.steps.contains(where: { $0.id == step }) else { throw Abort(.notFound) }
        try await SetupController.guardAccess(req, unlocked: step != "unlock")
        // Steps with nothing to fill in may send no body.
        let fields = req.body.data == nil ? Fields() : try req.content.decode(Fields.self)
        do {
            let response = try await self.save(step, fields: fields, req: req)
            if step != "unlock", step != "complete" {
                _ = try await req.settings.update { if !$0.setupStepsDone.contains(step) { $0.setupStepsDone.append(step) } }
            }
            return response
        } catch let error as CloudflareAPI.Failure {
            throw AtticError(.badRequest, "Cloudflare: \(error.description)")
        }
    }

    func moved(_ next: String, req: Request) async throws -> Response {
        let response = try await Moved(next: next).encodeResponse(for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    func save(_ step: String, fields: Fields, req: Request) async throws -> Response {
        let next = SetupController.next(after: step)
        switch step {
        case "unlock":
            let limiter = req.application.linkPasswordLimiter
            let key = "setup:\(req.clientIP)"
            try await limiter.check(key)
            guard let token = fields.token, await req.application.setupToken.verify(token) else {
                await limiter.recordFailure(key)
                throw AtticError(.notAuthenticated, "That setup token isn't right. Copy it from the container log: docker logs attic")
            }
            let name = (fields.name ?? "").trimmingCharacters(in: .whitespaces)
            _ = try await req.settings.update {
                if !name.isEmpty { $0.name = String(name.prefix(60)) }
                if let zone = fields.timeZone, TimeZone(identifier: zone) != nil { $0.timeZone = zone }
                if !$0.setupStepsDone.contains("unlock") { $0.setupStepsDone.append("unlock") }
            }
            let issued = await req.application.setupToken.issue()
            // "Unlock and restore": straight to restoring a move from another NAS.
            let response = try await self.moved(fields.restore == true ? "/setup/restore" : next, req: req)
            response.cookies[SetupController.cookieName] = SetupController.unlockCookie(req, token: issued, sameSite: .strict)
            return response

        case "system-check":
            let report = await SystemCheck.run(config: req.attic, helpers: req.application.helpers.states())
            guard report.canContinue else { throw AtticError(.badRequest, "Fix the failed checks, then choose Check again.") }

        case "storage":
            let quota = (fields.quotaGB ?? "").trimmingCharacters(in: .whitespaces)
            _ = try await req.settings.update {
                $0.defaultQuotaBytes = Double(quota).map { Int64($0 * 1_000_000_000) }
                $0.versionsToKeep = min(max(fields.versions ?? 10, 0), 100)
                $0.trashDays = min(max(fields.trashDays ?? 30, 1), 365)
            }

        case "home-network":
            try await self.saveHomeNetwork(fields, req: req)
            let remoteMode = fields.remoteMode ?? "home"
            try await self.saveRemoteAccess(fields, mode: remoteMode, req: req)
            // Stay on the page to show how the tunnel or tailnet check went, or to move to HTTPS.
            let lan = try await req.settings.current().lanURL
            let movesToHTTPS = !Web.isHTTPS(req) && lan?.hasPrefix("https://") == true
            if remoteMode == "cloudflare" || remoteMode == "tailscale" || movesToHTTPS {
                return try await self.moved("/setup/home-network", req: req)
            }

        case "owner-account":
            if try await UserRecord.query(on: req.db).filter(\.$role == .owner).first() != nil { break }
            // The key comes back from the page it was shown on; only someone past the setup
            // token can post here.
            guard let secret = fields.totpSecret, let code = fields.code, TOTP.verify(code, secret: secret) else {
                throw AtticError(.badRequest, "That two-factor code isn't right. Add the key to your authenticator app, then enter the code it shows.")
            }
            let username = fields.username ?? ""
            let displayName = fields.displayName ?? ""
            let owner = try await req.accounts.createOwner(
                username: username,
                displayName: displayName.isEmpty ? username : displayName,
                email: (fields.email ?? "").isEmpty ? nil : fields.email,
                password: fields.password ?? "",
            )
            owner.totpSecret = try req.application.identity.seal(secret)
            try await owner.update(on: req.db)
            await req.accounts.audit(user: owner, action: "owner_created", detail: "setup", ip: req.clientIP)

        case "email":
            if fields.skip == true || (fields.smtpHost ?? "").isEmpty {
                _ = try await req.settings.update { $0.smtp = nil }
                break
            }
            guard let host = fields.smtpHost, let from = fields.smtpFrom, from.contains("@") else {
                throw AtticError(.badRequest, "Enter the mail server and the address mail comes from.")
            }
            let sealed = try fields.smtpPassword.flatMap { $0.isEmpty ? nil : try req.application.identity.seal($0) }
            _ = try await req.settings.update {
                $0.smtp = .init(host: host, port: fields.smtpPort ?? 587, username: fields.smtpUser ?? "", sealedPassword: sealed, from: from, useTLS: true)
            }

        case "features":
            _ = try await req.settings.update {
                $0.publicLinksEnabled = fields.links == true
                $0.defaultLinkExpiryDays = min(max(fields.linkDays ?? 30, 1), $0.maxLinkExpiryDays == 0 ? 3650 : $0.maxLinkExpiryDays)
                $0.mcpEnabled = fields.mcp == true
            }

        case "invite":
            let lines = (fields.people ?? "").split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.isEmpty { break }
            let base = try await req.settings.current().publicBaseURL
                ?? URL(string: ServerSettings.homeHTTPURL(host: "attic.local", port: req.attic.httpPort))!
            for line in lines {
                let parts = line.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let display = parts[0]
                let username = parts.count > 1 ? parts[1] : display.lowercased().split(separator: " ").first.map(String.init) ?? display.lowercased()
                let (user, code) = try await req.accounts.createUser(AdminCreateUserRequest(username: username, displayName: display))
                await req.application.setupEvents.addInvite(SetupController.Invite(
                    name: user.displayName, username: user.username, code: code,
                    link: InviteLink(server: base, code: code).url.absoluteString,
                ))
            }
            // Stay on the page so the codes can be copied.
            return try await self.moved("/setup/invite", req: req)

        case "complete":
            _ = try await req.settings.update {
                $0.setupComplete = true
                if !$0.setupStepsDone.contains("complete") { $0.setupStepsDone.append("complete") }
            }
            await req.application.setupToken.clear()
            await req.application.setupEvents.reset()
            let lan = try await req.settings.current().lanURL
            let base = !Web.isHTTPS(req) && lan?.hasPrefix("https://") == true ? lan! : ""
            let response = try await self.moved(base + "/login?next=/server", req: req)
            response.cookies[SetupController.cookieName] = SetupController.expiredCookie
            return response

        default:
            throw Abort(.notFound)
        }
        return try await self.moved(next, req: req)
    }

    func saveHomeNetwork(_ fields: Fields, req: Request) async throws {
        // ATTIC_HTTPS_PORT is where Caddy listens whatever the form says.
        let port = req.attic.httpsPort ?? fields.port ?? 443
        let url: String
        switch fields.mode {
        case "domain":
            guard let host = fields.hostname?.trimmingCharacters(in: .whitespaces), host.contains(".") else {
                throw AtticError(.badRequest, "Enter the name on your domain, like attic.yourdomain.com.")
            }
            url = port == 443 ? "https://\(host)" : "https://\(host):\(port)"
        case "own-proxy":
            guard let proxy = fields.proxyURL, let parsed = URL(string: proxy), parsed.scheme == "https" else {
                throw AtticError(.badRequest, "Enter the HTTPS address your proxy serves Attic at.")
            }
            url = parsed.absoluteString
        default:
            // The server's own .local name, which the NAS already announces over Bonjour.
            let raw = (fields.localName ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let name = raw.isEmpty ? SetupLifecycle.localName() : raw
            guard SetupController.isLocalName(name) else {
                throw AtticError(.badRequest, "Enter your server's name on the network, ending in .local, like nas.local.")
            }
            // Browsers get plain HTTP, which needs no certificate; the apps reach Caddy's
            // HTTPS on `port` through `lanSecureURL`.
            let settings = try await req.settings.current()
            url = ServerSettings.homeHTTPURL(host: name, port: SetupController.homeHTTPPort(req: req, settings: settings))
        }
        _ = try await req.settings.update {
            $0.homeNetworkMode = ServerSettings.HomeNetworkMode(rawValue: fields.mode ?? "attic-local") ?? .atticLocal
            $0.httpsPort = port
            $0.lanURL = url
            // Marked here rather than after the step, so the helpers below start Caddy.
            if !$0.setupStepsDone.contains("home-network") { $0.setupStepsDone.append("home-network") }
        }
        try? await req.application.syncHelpers()
    }

    func saveRemoteAccess(_ fields: Fields, mode: String, req: Request) async throws {
        let events = req.application.setupEvents
        await events.reset()
        try await RemoteAccess.apply(
            RemoteAccess.Choice(
                mode: RemoteAccess.Mode(rawValue: mode) ?? .home,
                apiToken: fields.apiToken, publicHostname: fields.publicHostname,
                authKey: fields.authKey, tailnetName: fields.tailnetName, proxyURL: fields.remoteProxyURL,
            ),
            app: req.application, client: req.client, record: { await events.add($0) },
        )
    }
}
