import AtticAPI
import Crypto
import Fluent
import Vapor

/// The first-run wizard at `/setup`: nine steps from the setup token to a running server.
/// Reachable only from the home network, only until it finishes, and only with the token
/// printed in the container log.
struct SetupController: RouteCollection {
    struct Step: Sendable {
        var id: String
        var name: String
        var heading: String
        var lede: String
    }

    static let steps: [Step] = [
        Step(id: "unlock", name: "Unlock", heading: "Welcome to Attic",
             lede: "Set up your private cloud in about ten minutes. Every choice here can be changed later in Settings."),
        Step(id: "system-check", name: "System check", heading: "System check", lede: ""),
        Step(id: "storage", name: "Storage", heading: "Storage and quotas",
             lede: "Files live as ordinary files, so the NAS's own tools and backups keep working."),
        // Keeps the id "home-network" from when remote access was its own step: the helpers
        // and the HTTPS port check look for it, and so do setups already in progress.
        Step(id: "home-network", name: "Network", heading: "How your devices reach Attic",
             lede: "At home and away. HTTPS is turned on before any password is created."),
        Step(id: "owner-account", name: "Owner account", heading: "Create the owner account",
             lede: "The owner manages people, quotas and every server setting. You can add more admins later."),
        Step(id: "email", name: "Email", heading: "Email",
             lede: "Optional. Attic can email invitations and storage warnings. Skip it to share invite links yourself."),
        Step(id: "features", name: "Sharing", heading: "Sharing and assistants",
             lede: "Share links and AI assistants (MCP). Admins can change these any time."),
        Step(id: "invite", name: "Invite", heading: "Invite your family",
             lede: "Each person gets a one-time code to choose their own password in the app."),
        Step(id: "complete", name: "Ready", heading: "Attic is live", lede: ""),
    ]

    static let cookieName = "attic_setup"

    func boot(routes: any RoutesBuilder) throws {
        let setup = routes.grouped("setup")
        setup.get { req in req.redirect(to: "/setup/unlock") }
        setup.get("settings.json", use: self.settingsBackup)
        setup.get(":step", use: self.show)
        setup.post(":step", use: self.submit)
    }

    // MARK: Access

    static func proof(_ token: String, key: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(("setup:" + token).utf8), using: SymmetricKey(data: key))
        return Data(mac).base64EncodedString()
    }

    /// Throws a page-ending answer unless this request may use the wizard.
    func guardAccess(_ req: Request, step: String) async throws {
        guard try await req.application.isInSetupMode() else { throw Abort.redirect(to: "/") }
        guard Web.isLocal(req) || req.application.attic.isDevelopment || req.application.attic.isTesting else {
            throw Abort(.notFound)
        }
        guard step != "unlock" else { return }
        let token = await req.application.setupToken.token
        guard let token, req.cookies[Self.cookieName]?.string == Self.proof(token, key: req.application.identity.signingKeyData) else {
            throw Abort.redirect(to: "/setup/unlock")
        }
    }

    // MARK: Pages

    struct StepLink: Encodable {
        var id: String
        var name: String
        var number: String
        var state: String
    }

    struct Context: Encodable {
        var title: String
        var step: String
        var number: String
        var total = String(SetupController.steps.count)
        var heading: String
        var lede: String
        var serverName: String
        var version: String
        var steps: [StepLink]
        var error: String?
        var settings: ServerSettings
        var timeZones: [String] = []
        var selectedZone = ""
        /// True until someone picks a zone, so the page can suggest the browser's own.
        var suggestsZone = false
        var report: SystemCheck.Report?
        var totpSecret: String?
        var totpURL: String?
        var totpQR: String?
        var totpKey: String?
        var ownerExists = false
        var events: [CloudflareProvisioner.Event] = []
        var invites: [Invite] = []
        var endpoints: [Endpoint] = []
        var lanAddress: String?
        var localName = "attic.local"
        var remoteResult: String?
        var form: [String: String] = [:]
        var folders: [Folder] = []
        var port: HTTPSPort.Suggestion?
        /// Where the wizard continues once a domain's HTTPS is on, when this page is still
        /// plain HTTP.
        var httpsHandoff: String?
        var httpsAddress: String?
        /// The plain-HTTP address browsers use at home with the server's own name.
        var homeHTTPAddress: String?
    }

    /// A folder Attic keeps things in, named as it is on the NAS.
    struct Folder: Encodable, Sendable {
        var name: String
        var path: String
        var holds: String
    }

    struct Invite: Encodable, Sendable {
        var name: String
        var username: String
        var code: String
        var link: String
    }

    struct Endpoint: Encodable {
        var k: String
        var v: String
    }


    /// Every zone the server knows, with UTC added (Apple's list leaves it out), and the one
    /// to select: the saved zone, else the container's own (its TZ variable), else UTC.
    static func timeZones(saved: String, current: TimeZone = .current) -> (zones: [String], selected: String) {
        var zones = Set(TimeZone.knownTimeZoneIdentifiers)
        zones.insert("UTC")
        var selected = saved
        if saved == ServerSettings().timeZone, zones.contains(current.identifier) { selected = current.identifier }
        if !zones.contains(selected) { selected = "UTC" }
        return (zones.sorted(), selected)
    }
    static func number(_ index: Int) -> String { String(index + 1) }

    func context(_ req: Request, step id: String, error: String? = nil) async throws -> Context {
        guard let index = Self.steps.firstIndex(where: { $0.id == id }) else { throw Abort(.notFound) }
        let step = Self.steps[index]
        let settings = try await req.settings.current()
        let done = Set(settings.setupStepsDone)
        var context = Context(
            title: "\(step.name) – Attic setup",
            step: step.id,
            number: Self.number(index),
            heading: step.heading,
            lede: step.lede,
            serverName: settings.name,
            version: req.attic.version,
            steps: Self.steps.enumerated().map { offset, item in
                StepLink(id: item.id, name: item.name, number: Self.number(offset),
                         state: item.id == id ? "current" : done.contains(item.id) ? "done" : "todo")
            },
            error: error,
            settings: settings,
        )
        switch id {
        case "unlock":
            let (zones, selected) = Self.timeZones(saved: settings.timeZone)
            context.timeZones = zones
            context.selectedZone = selected
            context.suggestsZone = settings.timeZone == ServerSettings().timeZone
        case "system-check":
            let report = await SystemCheck.run(config: req.attic, helpers: req.application.helpers.states())
            context.report = report
            context.lede = report.summary
        case "storage":
            let config = req.attic
            context.lede = "Files live as ordinary files in \(config.dataDisplayPath), so the NAS's own tools and backups keep working."
            context.folders = [
                Folder(name: "Files", path: config.dataDisplayPath, holds: "Everyone's files, in users and shared"),
                Folder(name: "System", path: config.systemDisplayPath, holds: "The index, version history and backups"),
            ]
        case "home-network":
            context.events = await req.application.setupEvents.all()
            if !context.events.isEmpty, let remote = settings.remoteURL {
                context.remoteResult = settings.cloudflare != nil
                    ? "Attic created a Cloudflare tunnel. Away from home, apps reach it at \(remote)."
                    : "Away from home, apps reach Attic at \(remote)."
            }
            if settings.setupStepsDone.contains("home-network"), !Web.isHTTPS(req),
               let lan = settings.lanURL, lan.hasPrefix("https://") {
                context.httpsAddress = lan
                context.httpsHandoff = lan + "/setup/owner-account?handoff=" + (await req.application.setupToken.issueHandoff())
            }
            context.homeHTTPAddress = ServerSettings.homeHTTPURL(
                host: settings.homeNetworkMode == .atticLocal ? (settings.lanBaseURL?.host() ?? SetupLifecycle.localName()) : SetupLifecycle.localName(),
                port: Self.homeHTTPPort(req: req, settings: settings),
            )
            context.lanAddress = SetupLifecycle.lanAddress()
            context.localName = settings.homeNetworkMode == .atticLocal ? (settings.lanBaseURL?.host() ?? SetupLifecycle.localName()) : SetupLifecycle.localName()
            context.port = await HTTPSPort.suggestion(
                config: req.attic, settings: settings,
                isInUse: { await HTTPSPort.isListening(port: $0, on: req.eventLoop) },
            )
        case "owner-account":
            context.ownerExists = try await UserRecord.query(on: req.db).filter(\.$role == .owner).first() != nil
            let secret = req.method == .POST ? ((try? req.content.get(String.self, at: "totpSecret")) ?? TOTP.makeSecret()) : TOTP.makeSecret()
            context.form["totpSecret"] = secret
            context.totpSecret = secret.chunked(4)
            context.totpKey = secret
            let url = TOTP.provisioningURL(secret: secret, account: "owner", issuer: "Attic \(settings.name)")
            context.totpURL = url
            context.totpQR = QRCode(url)?.dataURL()
        case "invite":
            context.invites = await req.application.setupEvents.invites()
        case "complete":
            let users = try await UserRecord.query(on: req.db).count()
            context.lede = "Setup is done. \(users) \(users == 1 ? "account is" : "accounts are") ready."
            context.endpoints = [
                Endpoint(k: "At home", v: settings.lanURL ?? "Not set"),
                Endpoint(k: "Away from home", v: settings.remoteURL ?? "Home only"),
                Endpoint(k: "Share links", v: settings.publicLinksEnabled ? "On" : "Off"),
                Endpoint(k: "MCP for assistants", v: settings.mcpEnabled ? "\(settings.publicBaseURL?.absoluteString ?? "")/mcp" : "Off"),
            ]
        default:
            break
        }
        return context
    }

    @Sendable
    func show(req: Request) async throws -> Response {
        let step = req.parameters.get("step") ?? "unlock"
        // Arriving on the HTTPS address from the plain-HTTP one: unlock here too.
        if let ticket = req.query[String.self, at: "handoff"], try await req.application.isInSetupMode(),
           await req.application.setupToken.takeHandoff(ticket), let token = await req.application.setupToken.token {
            let response = req.redirect(to: "/setup/\(step)")
            response.cookies[Self.cookieName] = HTTPCookies.Value(
                string: Self.proof(token, key: req.application.identity.signingKeyData),
                maxAge: Int(SetupToken.lifetime), path: "/setup", isSecure: Web.isHTTPS(req), isHTTPOnly: true, sameSite: .lax,
            )
            return response
        }
        try await self.guardAccess(req, step: step)
        return try await self.render(req, step: step)
    }

    func render(_ req: Request, step: String, error: String? = nil, status: HTTPStatus = .ok) async throws -> Response {
        let context = try await self.context(req, step: step, error: error)
        // Typed, so older compilers pick the async overload rather than the EventLoopFuture one.
        let response: Response = try await req.view.render("setup", context).encodeResponse(status: status, for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    // MARK: Forms

    @Sendable
    func submit(req: Request) async throws -> Response {
        let step = req.parameters.get("step") ?? "unlock"
        try await self.guardAccess(req, step: step)
        do {
            let next = try await self.save(step, req: req)
            if step != "unlock" {
                _ = try await req.settings.update { if !$0.setupStepsDone.contains(step) { $0.setupStepsDone.append(step) } }
            }
            return next
        } catch let error as AtticError {
            return try await self.render(req, step: step, error: error.reason, status: .badRequest)
        } catch let error as CloudflareAPI.Failure {
            return try await self.render(req, step: step, error: "Cloudflare: \(error.description)", status: .badRequest)
        }
    }

    func next(after step: String) -> String {
        guard let index = Self.steps.firstIndex(where: { $0.id == step }), index + 1 < Self.steps.count else { return "/setup/complete" }
        return "/setup/\(Self.steps[index + 1].id)"
    }

    struct Fields: Content {
        var token: String?
        var name: String?
        var timeZone: String?
        var quotaGB: String?
        var versions: Int?
        var trashDays: Int?
        var mode: String?
        var remoteMode: String?
        var localName: String?
        var publicHostname: String?
        var tailnetName: String?
        var remoteProxyURL: String?
        var hostname: String?
        var port: Int?
        var proxyURL: String?
        var displayName: String?
        var username: String?
        var email: String?
        var password: String?
        var code: String?
        var totpSecret: String?
        var apiToken: String?
        var authKey: String?
        var smtpHost: String?
        var smtpPort: Int?
        var smtpUser: String?
        var smtpPassword: String?
        var smtpFrom: String?
        var skip: String?
        var links: String?
        var linkDays: Int?
        var mcp: String?
        var people: String?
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
            guard name.hasSuffix(".local"), name.count > 6, name.dropLast(6).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
                throw AtticError(.badRequest, "Enter your server's name on the network, ending in .local, like nas.local.")
            }
            // Browsers get plain HTTP, which needs no certificate; the apps reach Caddy's
            // HTTPS on `port` through `lanSecureURL`.
            url = ServerSettings.homeHTTPURL(host: name, port: Self.homeHTTPPort(req: req, settings: try await req.settings.current()))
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
        await req.application.setupEvents.reset()
        switch mode {
        case "cloudflare":
            guard let token = fields.apiToken, !token.isEmpty, let host = fields.publicHostname?.trimmingCharacters(in: .whitespaces).lowercased(), host.contains(".") else {
                throw AtticError(.badRequest, "Paste a Cloudflare API token and the public address, like attic.yourdomain.com.")
            }
            var provisioner = CloudflareProvisioner(app: req.application, api: CloudflareAPI(token: token, client: req.client))
            do {
                let cloudflare = try await provisioner.provision(hostname: host)
                _ = try await req.settings.update {
                    $0.cloudflare = cloudflare
                    $0.tailscale = nil
                    $0.remoteURL = "https://\(host)"
                }
                try? await req.application.syncHelpers()
                _ = await provisioner.verify(hostname: host)
            } catch {
                await req.application.setupEvents.add(provisioner.events)
                throw error
            }
            await req.application.setupEvents.add(provisioner.events)
        case "tailscale":
            guard let key = fields.authKey, key.hasPrefix("tskey-"), let host = fields.tailnetName?.trimmingCharacters(in: .whitespaces).lowercased(), host.contains(".") else {
                throw AtticError(.badRequest, "Paste a Tailscale auth key (tskey-…) and the machine's full name, like attic.tail1234.ts.net.")
            }
            _ = try await req.settings.update {
                $0.tailscale = .init(sealedAuthKey: try req.application.identity.seal(key), hostname: String(host.split(separator: ".").first ?? "attic"),
                                     tailnetName: host.split(separator: ".").dropFirst().joined(separator: "."))
                $0.cloudflare = nil
                $0.remoteURL = "https://\(host)"
            }
            try? await req.application.syncHelpers()
            let result = try? await Helpers.tailscale(["up", "--authkey=\(key)", "--hostname=\(host.split(separator: ".").first ?? "attic")"], config: req.attic)
            await req.application.setupEvents.add([.init(time: "", area: "tailscale", text: result == nil ? "couldn't reach tailscaled" : "connected", ok: result != nil)])
        case "own-proxy":
            guard let proxy = fields.remoteProxyURL, let url = URL(string: proxy), url.scheme == "https" else {
                throw AtticError(.badRequest, "Enter the HTTPS address your proxy serves Attic at.")
            }
            _ = try await req.settings.update {
                $0.remoteURL = url.absoluteString
                $0.cloudflare = nil
                $0.tailscale = nil
            }
        default:
            _ = try await req.settings.update {
                $0.remoteURL = nil
                $0.cloudflare = nil
                $0.tailscale = nil
            }
            try? await req.application.syncHelpers()
        }
    }

    func save(_ step: String, req: Request) async throws -> Response {
        // Steps with nothing to fill in post an empty form.
        let fields = (try? req.content.decode(Fields.self)) ?? Fields()
        let next = req.redirect(to: self.next(after: step))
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
            next.cookies[Self.cookieName] = HTTPCookies.Value(
                string: Self.proof(issued, key: req.application.identity.signingKeyData),
                maxAge: Int(SetupToken.lifetime), path: "/setup", isHTTPOnly: true, sameSite: .strict,
            )
            return next

        case "system-check":
            let report = await SystemCheck.run(config: req.attic, helpers: req.application.helpers.states())
            guard report.canContinue else { throw AtticError(.badRequest, "Fix the failed checks, then choose Check again.") }
            return next

        case "storage":
            let quota = (fields.quotaGB ?? "").trimmingCharacters(in: .whitespaces)
            _ = try await req.settings.update {
                $0.defaultQuotaBytes = Double(quota).map { Int64($0 * 1_000_000_000) }
                $0.versionsToKeep = min(max(fields.versions ?? 10, 0), 100)
                $0.trashDays = min(max(fields.trashDays ?? 30, 1), 365)
            }
            return next

        case "home-network":
            try await self.saveHomeNetwork(fields, req: req)
            let remoteMode = fields.remoteMode ?? "home"
            try await self.saveRemoteAccess(fields, mode: remoteMode, req: req)
            // Stay on the page to show how the tunnel or tailnet check went.
            let lan = try await req.settings.current().lanURL
            let movesToHTTPS = !Web.isHTTPS(req) && lan?.hasPrefix("https://") == true
            if remoteMode == "cloudflare" || remoteMode == "tailscale" || movesToHTTPS {
                _ = try await req.settings.update { if !$0.setupStepsDone.contains(step) { $0.setupStepsDone.append(step) } }
                return req.redirect(to: "/setup/home-network")
            }
            return next

        case "owner-account":
            if try await UserRecord.query(on: req.db).filter(\.$role == .owner).first() != nil { return next }
            // The key comes back from the form it was shown on; only someone past the
            // setup token can post here.
            guard let secret = fields.totpSecret, let code = fields.code, TOTP.verify(code, secret: secret) else {
                throw AtticError(.badRequest, "That two-factor code isn't right. Add the key to your authenticator app, then enter the code it shows.")
            }
            let owner = try await req.accounts.createOwner(
                username: fields.username ?? "",
                displayName: (fields.displayName ?? "").isEmpty ? (fields.username ?? "") : fields.displayName!,
                email: (fields.email ?? "").isEmpty ? nil : fields.email,
                password: fields.password ?? "",
            )
            owner.totpSecret = try req.application.identity.seal(secret)
            try await owner.update(on: req.db)
            await req.accounts.audit(user: owner, action: "owner_created", detail: "setup", ip: req.clientIP)
            return next

        case "email":
            if fields.skip != nil || (fields.smtpHost ?? "").isEmpty {
                _ = try await req.settings.update { $0.smtp = nil }
                return next
            }
            guard let host = fields.smtpHost, let from = fields.smtpFrom, from.contains("@") else {
                throw AtticError(.badRequest, "Enter the mail server and the address mail comes from.")
            }
            let sealed = try fields.smtpPassword.flatMap { $0.isEmpty ? nil : try req.application.identity.seal($0) }
            _ = try await req.settings.update {
                $0.smtp = .init(host: host, port: fields.smtpPort ?? 587, username: fields.smtpUser ?? "", sealedPassword: sealed, from: from, useTLS: true)
            }
            return next

        case "features":
            _ = try await req.settings.update {
                $0.publicLinksEnabled = fields.links == "on"
                $0.defaultLinkExpiryDays = min(max(fields.linkDays ?? 30, 1), $0.maxLinkExpiryDays == 0 ? 3650 : $0.maxLinkExpiryDays)
                $0.mcpEnabled = fields.mcp == "on"
            }
            return next

        case "invite":
            let lines = (fields.people ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.isEmpty { return next }
            let base = try await req.settings.current().publicBaseURL ?? URL(string: ServerSettings.homeHTTPURL(host: "attic.local", port: req.attic.httpPort))!
            for line in lines {
                let parts = line.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let display = parts[0]
                let username = parts.count > 1 ? parts[1] : display.lowercased().split(separator: " ").first.map(String.init) ?? display.lowercased()
                let (user, code) = try await req.accounts.createUser(AdminCreateUserRequest(username: username, displayName: display))
                await req.application.setupEvents.addInvite(Invite(
                    name: user.displayName, username: user.username, code: code,
                    link: InviteLink(server: base, code: code).url.absoluteString,
                ))
            }
            // Stay on the page so the codes can be copied.
            return req.redirect(to: "/setup/invite")

        case "complete":
            _ = try await req.settings.update {
                $0.setupComplete = true
                if !$0.setupStepsDone.contains("complete") { $0.setupStepsDone.append("complete") }
            }
            await req.application.setupToken.clear()
            await req.application.setupEvents.reset()
            let lan = try await req.settings.current().lanURL
            let base = !Web.isHTTPS(req) && lan?.hasPrefix("https://") == true ? lan! : ""
            let response = req.redirect(to: base + "/login?next=/admin")
            response.cookies[Self.cookieName] = HTTPCookies.Value(string: "", expires: Date(timeIntervalSince1970: 0), path: "/setup")
            return response

        default:
            throw Abort(.notFound)
        }
    }

    /// The port browsers reach Attic's plain HTTP on. The address this page was opened at
    /// says it best, since Docker may publish 8080 as another port; failing that, the
    /// saved home address's, then `ATTIC_HTTP_PORT`.
    static func homeHTTPPort(req: Request, settings: ServerSettings) -> Int {
        if !Web.isHTTPS(req), let host = req.headers.first(name: .host), let colon = host.lastIndex(of: ":"),
           !host[colon...].contains("]"), let port = Int(host[host.index(after: colon)...]) {
            return port
        }
        if let lan = settings.lanBaseURL, lan.scheme == "http", let port = lan.port { return port }
        return req.attic.httpPort
    }

    /// "Download settings backup": the settings with secrets still sealed, for a reinstall.
    @Sendable
    func settingsBackup(req: Request) async throws -> Response {
        try await self.guardAccess(req, step: "complete")
        let settings = try await req.settings.current()
        let response = Response(status: .ok)
        try response.content.encode(settings, as: .json)
        response.headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"attic-settings.json\"")
        return response
    }
}

/// What the Cloudflare and invite steps did, shown on the next page.
actor SetupEvents {
    private var events: [CloudflareProvisioner.Event] = []
    private var invited: [SetupController.Invite] = []

    func add(_ new: [CloudflareProvisioner.Event]) { self.events += new }
    func all() -> [CloudflareProvisioner.Event] { self.events }
    func addInvite(_ invite: SetupController.Invite) { self.invited.append(invite) }
    func invites() -> [SetupController.Invite] { self.invited }

    func reset() {
        self.events = []
    }
}

extension Application {
    private struct SetupEventsKey: StorageKey {
        typealias Value = SetupEvents
    }

    var setupEvents: SetupEvents {
        if let events = self.storage[SetupEventsKey.self] { return events }
        let events = SetupEvents()
        self.storage[SetupEventsKey.self] = events
        return events
    }
}

extension String {
    /// `ABCDEFGH` → `ABCD EFGH`, for reading a key aloud or typing it.
    func chunked(_ size: Int) -> String {
        stride(from: 0, to: self.count, by: size).map { offset -> String in
            let start = self.index(self.startIndex, offsetBy: offset)
            let end = self.index(start, offsetBy: size, limitedBy: self.endIndex) ?? self.endIndex
            return String(self[start ..< end])
        }.joined(separator: " ")
    }
}
