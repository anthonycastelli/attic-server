import AtticAPI
import Fluent
import Vapor

/// The admin console: people, storage, links and health. Reachable from the home network
/// (and Tailscale) only, unless the owner allows it from anywhere.
struct AdminWebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let admin = routes.grouped("admin")
        admin.get(use: self.people)
        admin.get("storage", use: self.storage)
        admin.get("links", use: self.links)
        admin.post("short-links", use: self.saveShortLinks)
        admin.get("health", use: self.health)
        admin.get("network", use: self.network)
        admin.post("network", use: self.saveNetwork)
        admin.post("network", "check", use: self.checkNetwork)
        admin.get("users", ":userID", "password", use: self.passwordPage)
        admin.post("users", ":userID", "password", use: self.setPassword)
        admin.get("move", use: self.movePage)
        admin.post("move", use: self.prepareMove)
        admin.get("move", "file", use: self.downloadMoveFile)
        admin.post("move", "cancel", use: self.cancelMove)
        admin.post("move", "check", use: self.checkMoveFiles)
    }

    struct Stat: Encodable {
        var label: String
        var value: String
        var detail: String
    }

    struct Context: Encodable {
        var title: String
        var section = "admin"
        var tab: String
        var user: Web.ShellUser
        var heading: String
        var lede: String
        var stats: [Stat]
        var notice: String?
        var columns: [String]
        var rows: [WebController.ListRow]
        var empty: String
        var shortLinks: ShortLinkPanel?
    }

    struct ShortLinkPanel: Encodable {
        var domains: [ShortDomainRow]
        var hasRemote: Bool
        var viaCloudflare: Bool
        var saved: Bool
        var error: String?
    }

    struct ShortDomainRow: Encodable {
        var host: String
        var example: String
        var isDefault: Bool
        var managedInCloudflare: Bool
        /// People who picked this domain, plus everyone on the default for the default one.
        var people: String
    }

    func requireAdmin(_ req: Request) async throws -> (AuthContext, UserDTO, ServerSettings) {
        let context = try Web.requireUser(req)
        guard context.user.role.isAdmin else { throw Abort(.forbidden) }
        let settings = try await req.settings.current()
        guard Web.isLocal(req) || settings.remoteAdminAllowed else {
            throw Abort(.notFound)
        }
        return try await (context, req.accounts.userDTO(context.user), settings)
    }

    @Sendable
    func people(req: Request) async throws -> View {
        let (context, me, settings) = try await self.requireAdmin(req)
        let users = try await UserRecord.query(on: req.db).sort(\.$usedBytes, .descending).all()
        let devices = try await DeviceRecord.query(on: req.db).filter(\.$revokedAt == nil).all()
        let links = try await ShareLinkRecord.query(on: req.db).filter(\.$revokedAt == nil).all().filter { $0.isActive() }
        let report = try await req.store.storageReport()
        let weekAhead = Date().addingTimeInterval(7 * 86400)

        var notice = req.query[String.self, at: "passwordSet"].map { "\($0)'s password is set. Let them know the new one." }
        var rows: [WebController.ListRow] = []
        for user in users {
            let dto = try await req.accounts.userDTO(user)
            let id = try user.requireID()
            if notice == nil, dto.quotaLevel != .normal, let quota = dto.quotaBytes, let fraction = dto.quotaFraction {
                notice = "\(dto.displayName) is at \(Int(fraction * 100))% of a \(Web.size(quota)) quota."
            }
            let deviceCount = devices.filter { $0.$user.id == id && $0.platform != .web }.count
            var actions = [
                WebController.ListAction(kind: "user", name: "quota", title: "Quota", id: id, label: dto.username,
                                         extra: dto.quotaBytes.map { String(format: "%.0f", Double($0) / 1e9) }),
            ]
            if id != context.userID, user.role == .member || context.user.role == .owner {
                actions.append(WebController.ListAction(kind: "user", name: "set-password", title: "Set Password", id: id, label: dto.username))
            }
            if user.role != .owner {
                actions.append(WebController.ListAction(kind: "user", name: "reset", title: dto.status == .invited ? "New Invite" : "Sign-In Code", id: id, label: dto.username))
                actions.append(WebController.ListAction(kind: "user", name: "disable", title: dto.status == .disabled ? "Turn On" : "Turn Off",
                                                        id: id, label: dto.username, extra: dto.status.rawValue))
                if id != context.userID {
                    actions.append(WebController.ListAction(kind: "user", name: "delete", title: "Delete", id: id, label: dto.username, style: "danger"))
                }
            }
            rows.append(WebController.ListRow(
                cells: [
                    "\(dto.displayName) (\(dto.username))",
                    dto.status == .active ? dto.role.rawValue.capitalized : "\(dto.role.rawValue.capitalized) · \(dto.status.rawValue)",
                    dto.quotaBytes.map { "\(Web.size(dto.usedBytes)) of \(Web.size($0))" } ?? Web.size(dto.usedBytes),
                    "\(deviceCount)",
                    dto.lastSeenAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Never",
                ],
                actions: actions,
                meter: .quota(used: dto.usedBytes, of: dto.quotaBytes, column: 2),
            ))
        }
        let total = max(report.volumeTotalBytes, 1)
        return try await req.view.render("admin", Context(
            title: "People – Attic admin",
            tab: "people",
            user: Web.shellUser(me),
            heading: "People",
            lede: "Accounts, quotas and devices for everyone on this server.",
            stats: [
                Stat(label: "Storage used", value: String(format: "%.1f%%", Double(report.atticUsedBytes) / Double(total) * 100),
                     detail: "\(Web.size(report.atticUsedBytes)) of \(Web.size(report.volumeTotalBytes))"),
                Stat(label: "Active share links", value: "\(links.count)",
                     detail: "\(links.filter { ($0.expiresAt ?? .distantFuture) < weekAhead }.count) expire this week"),
                Stat(label: "Devices syncing", value: "\(devices.filter { $0.platform == .macOS || $0.platform == .iOS }.count)", detail: "Signed in"),
            ],
            notice: notice,
            columns: ["Name", "Role", "Storage", "Devices", "Last active"],
            rows: rows,
            empty: "No one yet.",
        ))
    }

    @Sendable
    func storage(req: Request) async throws -> View {
        let (_, me, settings) = try await self.requireAdmin(req)
        let report = try await req.store.storageReport()
        return try await req.view.render("admin", Context(
            title: "Storage – Attic admin",
            tab: "storage",
            user: Web.shellUser(me),
            heading: "Storage",
            lede: "Each person's files, trash and older versions count toward their quota. Attic keeps \(Int(settings.reserveFraction * 100))% of the disk free.",
            stats: [
                Stat(label: "Disk", value: Web.size(report.volumeTotalBytes), detail: "\(Web.size(report.volumeFreeBytes)) free"),
                Stat(label: "Used by Attic", value: Web.size(report.atticUsedBytes), detail: "\(report.users.count) people"),
                Stat(label: "Versions kept", value: "\(settings.versionsToKeep)", detail: "per file · trash \(settings.trashDays) days"),
            ],
            columns: ["Person", "Used", "Quota"],
            rows: report.users.map {
                WebController.ListRow(cells: [$0.username, Web.size($0.usedBytes), $0.quotaBytes.map(Web.size) ?? "None"], actions: [],
                                      meter: .quota(used: $0.usedBytes, of: $0.quotaBytes, column: 1))
            },
            empty: "No one yet.",
        ))
    }

    @Sendable
    func links(req: Request) async throws -> View {
        let (_, me, _) = try await self.requireAdmin(req)
        let records = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$revokedAt == nil)
            .sort(\.$createdAt, .descending)
            .all()
            .filter { $0.isActive() }
        let links = try await req.sharing.dtos(records)
        let settings = try await req.settings.current()
        return try await req.view.render("admin", Context(
            title: "Links – Attic admin",
            tab: "links",
            user: Web.shellUser(me),
            heading: "Share links",
            lede: "Every active link on the server. Revoking one stops it working at once.",
            stats: [
                Stat(label: "Active links", value: "\(links.count)", detail: settings.publicLinksEnabled ? "Links are on" : "Links are turned off"),
                Stat(label: "Default expiry", value: "\(settings.defaultLinkExpiryDays) days", detail: "Longest allowed \(settings.maxLinkExpiryDays) days"),
            ],
            columns: ["Item", "Shared by", "Details"],
            rows: links.map {
                WebController.ListRow(
                    cells: [$0.itemName, $0.createdBy, WebController.linkSummary($0)],
                    actions: [WebController.ListAction(name: "revoke-link", title: "Revoke", id: $0.id, label: $0.itemName, style: "danger", admin: true)],
                )
            },
            empty: "No active links.",
            shortLinks: ShortLinkPanel(
                domains: Self.shortDomainRows(settings: settings, choices: UserRecord.query(on: req.db).all().map(\.shortLinkDomain)),
                hasRemote: settings.remoteBaseURL != nil,
                viaCloudflare: settings.cloudflare != nil,
                saved: req.query[String.self, at: "saved"] != nil,
                error: req.query[String.self, at: "error"],
            ),
        ))
    }

    static func shortDomainRows(settings: ServerSettings, choices: [String?]) -> [ShortDomainRow] {
        let domains = settings.shortLinkDomains
        let hosts = Set(domains.map(\.host))
        return domains.enumerated().map { index, domain in
            let count = choices.filter { choice in
                choice == domain.host || (index == 0 && choice != ShortLinks.off && !hosts.contains(choice ?? ""))
            }.count
            return ShortDomainRow(
                host: domain.host,
                example: "https://\(domain.host)/abc123",
                isDefault: index == 0,
                managedInCloudflare: domain.dnsRecordID != nil,
                people: count == 1 ? "1 person" : "\(count) people",
            )
        }
    }

    struct ShortLinkForm: Content {
        /// `add`, `remove` or `default`.
        var action: String
        var host: String?
    }

    @Sendable
    func saveShortLinks(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, settings) = try await self.requireAdmin(req)
        let form = try req.content.decode(ShortLinkForm.self)
        let fail = { (message: String) in
            req.redirect(to: "/admin/links?error=" + (message.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
        var domains = settings.shortLinkDomains
        switch form.action {
        case "add":
            guard let host = form.host.flatMap(ShortLinks.normalizedHost) else {
                return fail("Enter just a domain, like atc.li or go.yourdomain.com.")
            }
            do {
                let short = try await ShortLinks.connect(host: host, app: req.application, client: req.client)
                domains.append(short)
            } catch let error as AtticError {
                return fail(error.reason)
            }
            await req.accounts.audit(user: context.user, action: "short_domain_added", detail: host, ip: req.clientIP)
        case "remove":
            guard let index = domains.firstIndex(where: { $0.host == form.host }) else { return fail("That short domain is already gone.") }
            await ShortLinks.disconnect(domains[index], app: req.application, client: req.client)
            domains.remove(at: index)
            await req.accounts.audit(user: context.user, action: "short_domain_removed", detail: form.host ?? "", ip: req.clientIP)
        case "default":
            guard let index = domains.firstIndex(where: { $0.host == form.host }) else { return fail("That short domain isn't set up.") }
            domains.insert(domains.remove(at: index), at: 0)
            await req.accounts.audit(user: context.user, action: "short_domain_default", detail: form.host ?? "", ip: req.clientIP)
        default:
            throw Abort(.badRequest)
        }
        try await req.settings.update { $0.setShortLinkDomains(domains) }
        return req.redirect(to: "/admin/links?saved=1")
    }

    @Sendable
    func health(req: Request) async throws -> View {
        let (_, me, _) = try await self.requireAdmin(req)
        let report = try await req.application.healthReport()
        return try await req.view.render("admin", Context(
            title: "Health – Attic admin",
            tab: "health",
            user: Web.shellUser(me),
            heading: "Health",
            lede: "Attic \(report.version), running for \(Self.duration(report.uptimeSeconds)).",
            stats: [
                Stat(label: "Items", value: "\(report.itemCount)", detail: "files and folders"),
                Stat(label: "Last backup", value: report.lastBackupAt.map(Web.day) ?? "Never", detail: "of the index, nightly"),
                Stat(label: "Last full scan", value: report.lastReconcileAt.map(Web.day) ?? "Never", detail: "every 6 hours"),
            ],
            columns: ["Helper or event", "State"],
            rows: report.helpers.map { WebController.ListRow(cells: [$0.name, $0.state], actions: []) }
                + report.recentErrors.map { WebController.ListRow(cells: ["Error", $0], actions: []) },
            empty: "No helpers running and no recent errors.",
        ))
    }

    // MARK: Setting someone's password

    struct PasswordContext: Encodable {
        var title: String
        var section = "admin"
        var user: Web.ShellUser
        var personID: UUID
        var personName: String
        var username: String
        var deviceCount: Int
        var error: String?
    }

    func passwordContext(_ req: Request, error: String? = nil) async throws -> PasswordContext {
        let (_, me, _) = try await self.requireAdmin(req)
        guard let id = req.parameters.get("userID", as: UUID.self), let person = try await UserRecord.find(id, on: req.db) else {
            throw Abort(.notFound)
        }
        let devices = try await DeviceRecord.query(on: req.db)
            .filter(\.$user.$id == id)
            .filter(\.$revokedAt == nil)
            .count()
        return PasswordContext(
            title: "Set Password – Attic admin",
            user: Web.shellUser(me),
            personID: id,
            personName: person.displayName,
            username: person.username,
            deviceCount: devices,
            error: error,
        )
    }

    @Sendable
    func passwordPage(req: Request) async throws -> View {
        try await req.view.render("admin-password", self.passwordContext(req))
    }

    struct PasswordForm: Content {
        var password: String
        var confirm: String
        var signOutDevices: String?
    }

    @Sendable
    func setPassword(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, _) = try await self.requireAdmin(req)
        let form = try req.content.decode(PasswordForm.self)
        guard let id = req.parameters.get("userID", as: UUID.self), let person = try await UserRecord.find(id, on: req.db) else {
            throw Abort(.notFound)
        }
        do {
            guard form.password == form.confirm else { throw AtticError(.badRequest, "The two passwords don't match.") }
            try await req.accounts.setPassword(of: person, to: form.password, signOutDevices: form.signOutDevices == "on",
                                               by: context.user, ip: req.clientIP)
            let name = person.displayName.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            return req.redirect(to: "/admin?passwordSet=\(name)")
        } catch let error as AtticError {
            return try await req.view.render("admin-password", self.passwordContext(req, error: error.reason))
                .encodeResponse(status: .badRequest, for: req)
        }
    }

    static func duration(_ seconds: Int) -> String {
        if seconds < 3600 { return "\(seconds / 60) minutes" }
        if seconds < 86400 { return "\(seconds / 3600) hours" }
        return "\(seconds / 86400) days"
    }
}
