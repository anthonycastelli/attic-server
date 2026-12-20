import AtticAPI
import Fluent
import Vapor

/// The web app's Server pages (admins only): people, settings, network, sign-in methods, storage and moving the server.
///
/// Registered under `/api/v1`; routes go under `web/` unless the apps' API already has
/// what the page needs. Cookie-signed changes need `X-Attic-Web` (the web app always sends it).
///
/// Everything here answers only from the home network (and Tailscale), unless the owner
/// allows the Server pages from anywhere: away from home it's a 404, as the pages were.
struct AdminWebAPIController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let admin = routes.grouped("web", "admin")

        admin.get("people", use: self.people)
        admin.post("people", use: self.createPerson)
        admin.get("people", ":userID", use: self.person)
        admin.patch("people", ":userID", use: self.savePerson)
        admin.post("people", ":userID", "invite", use: self.newCode)
        admin.post("people", ":userID", "status", use: self.setStatus)
        admin.post("people", ":userID", "password", use: self.setPassword)
        admin.delete("people", ":userID", "devices", ":deviceID", use: self.signOutDevice)
        admin.delete("people", ":userID", "devices", use: self.signOutAllDevices)
        admin.post("people", ":userID", "delete", use: self.deletePerson)

        admin.get("storage", use: self.storage)
        admin.get("links", use: self.links)
        admin.delete("links", ":linkID", use: self.revokeLink)
        admin.post("short-links", use: self.saveShortLinks)
        admin.get("health", use: self.health)

        admin.get("settings", use: self.settings)
        admin.put("settings", use: self.saveSettings)
        admin.get("sign-in", use: self.signIn)
        admin.put("sign-in", use: self.saveSignIn)
        admin.get("network", use: self.network)
        admin.put("network", use: self.saveNetwork)
        admin.post("network", "check", use: self.checkNetwork)
        admin.get("move", use: self.move)
        admin.post("move", use: self.prepareMove)
        admin.post("move", "cancel", use: self.cancelMove)
        admin.post("move", "check", use: self.checkMoveFiles)
        admin.get("update", use: self.update)
        admin.post("update", "check", use: self.checkForUpdate)
        admin.post("update", "install", use: self.installUpdate)
    }

    /// Open Graph tags put into the app's page for addresses that need them before any
    /// script runs. Checked in order; the first that answers wins.
    static let headProviders: [SPA.HeadProvider] = []

    // MARK: - Shared

    /// An admin, on the home network unless the owner allows the Server pages from anywhere.
    static func requireAdmin(_ req: Request) async throws -> (AuthContext, ServerSettings) {
        let context = try req.requireAdmin()
        let settings = try await req.settings.current()
        guard Web.isLocal(req) || settings.remoteAdminAllowed else {
            throw AtticError(.notFound, "The Server pages open only on the home network, unless the owner allows them from anywhere.")
        }
        return (context, settings)
    }

    /// JSON that no cache keeps: these answers carry codes, logs and people's details.
    static func json(_ value: some Encodable, status: HTTPStatus = .ok) throws -> Response {
        let response = Response(status: status)
        try response.content.encode(value, as: .json)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    struct Stat: Encodable {
        var label: String
        var value: String
        var detail: String
    }

    /// A quota bar: how full, and its warning colour (normal, warning, critical or full).
    struct Meter: Encodable {
        var percent: Int
        var level: String

        static func quota(used: Int64, of quota: Int64?) -> Meter? {
            guard let quota, quota > 0 else { return nil }
            let fraction = Double(used) / Double(quota)
            return Meter(percent: min(100, Int((fraction * 100).rounded())), level: QuotaLevel(fraction: fraction).rawValue)
        }
    }

    /// Storage, Links and Health: a heading, a few numbers and a table.
    struct TablePage: Encodable {
        var heading: String
        var lede: String
        var stats: [Stat]
        var notice: String?
        var columns: [String]
        var rows: [Row]
        var empty: String
        var shortLinks: ShortLinkPanel?

        struct Row: Encodable {
            /// The link a Revoke button acts on.
            var id: UUID?
            var cells: [String]
            /// Which cell the meter sits under.
            var meterColumn: Int?
            var meter: Meter?
        }
    }

    /// `1 TB` for a whole number of terabytes, else gigabytes: `200 GB`, `0.5 GB`.
    static func quotaText(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000_000, bytes % 1_000_000_000_000 == 0 { return "\(bytes / 1_000_000_000_000) TB" }
        return self.gbString(bytes) + " GB"
    }

    static func gbString(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1e9
        return gb == gb.rounded() ? String(Int(gb)) : String(format: "%.1f", gb)
    }

    static func duration(_ seconds: Int) -> String {
        if seconds < 3600 { return "\(seconds / 60) minutes" }
        if seconds < 86400 { return "\(seconds / 3600) hours" }
        return "\(seconds / 86400) days"
    }

    // MARK: - Storage

    @Sendable
    func storage(req: Request) async throws -> Response {
        let (_, settings) = try await Self.requireAdmin(req)
        let report = try await req.store.storageReport()
        return try Self.json(TablePage(
            heading: "Storage",
            lede: "Each person's files, trash and older versions count toward their quota. Attic keeps \(Int(settings.reserveFraction * 100))% of the disk free.",
            stats: [
                Stat(label: "Disk", value: Web.size(report.volumeTotalBytes), detail: "\(Web.size(report.volumeFreeBytes)) free"),
                Stat(label: "Used by Attic", value: Web.size(report.atticUsedBytes), detail: "\(report.users.count) people"),
                Stat(label: "Versions kept", value: "\(settings.versionsToKeep)", detail: "per file · trash \(settings.trashDays) days"),
            ],
            notice: "New people get \(settings.defaultQuotaBytes.map(Self.quotaText) ?? "no limit"). Change the default, versions and trash in Settings.",
            columns: ["Person", "Used", "Quota"],
            rows: report.users.map {
                TablePage.Row(cells: [$0.username, Web.size($0.usedBytes), $0.quotaBytes.map(Web.size) ?? "None"],
                              meterColumn: 1, meter: .quota(used: $0.usedBytes, of: $0.quotaBytes))
            },
            empty: "No one yet.",
        ))
    }

    // MARK: - Links

    struct ShortLinkPanel: Encodable {
        var domains: [ShortDomainRow]
        var hasRemote: Bool
        var viaCloudflare: Bool
    }

    struct ShortDomainRow: Encodable {
        var host: String
        var example: String
        var isDefault: Bool
        var managedInCloudflare: Bool
        /// People who picked this domain, plus everyone on the default for the default one.
        var people: String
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

    static func shortLinkPanel(_ req: Request, settings: ServerSettings) async throws -> ShortLinkPanel {
        let choices = try await UserRecord.query(on: req.db).all().map(\.shortLinkDomain)
        return ShortLinkPanel(
            domains: self.shortDomainRows(settings: settings, choices: choices),
            hasRemote: settings.remoteBaseURL != nil,
            viaCloudflare: settings.cloudflare != nil,
        )
    }

    @Sendable
    func links(req: Request) async throws -> Response {
        let (_, settings) = try await Self.requireAdmin(req)
        let records = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$revokedAt == nil)
            .sort(\.$createdAt, .descending)
            .all()
            .filter { $0.isActive() }
        let links = try await req.sharing.dtos(records)
        let panel = try await Self.shortLinkPanel(req, settings: settings)
        return try Self.json(TablePage(
            heading: "Share links",
            lede: "Every active link on the server. Revoking one stops it working at once.",
            stats: [
                Stat(label: "Active links", value: "\(links.count)", detail: settings.publicLinksEnabled ? "Links are on" : "Links are turned off"),
                Stat(label: "Default expiry", value: "\(settings.defaultLinkExpiryDays) days",
                     detail: settings.maxLinkExpiryDays == 0 ? "No longest limit" : "Longest allowed \(settings.maxLinkExpiryDays) days"),
            ],
            columns: ["Item", "Shared by", "Details"],
            rows: links.map { TablePage.Row(id: $0.id, cells: [$0.itemName, $0.createdBy, WebController.linkSummary($0)]) },
            empty: "No active links.",
            shortLinks: panel,
        ))
    }

    /// The apps' admin revoke, behind the home-network check.
    @Sendable
    func revokeLink(req: Request) async throws -> HTTPStatus {
        _ = try await Self.requireAdmin(req)
        return try await AdminController().revokeLink(req: req)
    }

    struct ShortLinkBody: Content {
        /// `add`, `remove` or `default`.
        var action: String
        var host: String?
    }

    /// Adds, removes or picks the default short domain; answers with the panel as it is now.
    @Sendable
    func saveShortLinks(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let body = try req.content.decode(ShortLinkBody.self)
        var domains = settings.shortLinkDomains
        switch body.action {
        case "add":
            guard let host = body.host.flatMap(ShortLinks.normalizedHost) else {
                throw AtticError(.badRequest, "Enter just a domain, like atc.li or go.yourdomain.com.")
            }
            let short = try await ShortLinks.connect(host: host, app: req.application, client: req.client)
            domains.append(short)
            await req.accounts.audit(user: context.user, action: "short_domain_added", detail: host, ip: req.clientIP)
        case "remove":
            guard let index = domains.firstIndex(where: { $0.host == body.host }) else {
                throw AtticError(.badRequest, "That short domain is already gone.")
            }
            await ShortLinks.disconnect(domains[index], app: req.application, client: req.client)
            domains.remove(at: index)
            await req.accounts.audit(user: context.user, action: "short_domain_removed", detail: body.host ?? "", ip: req.clientIP)
        case "default":
            guard let index = domains.firstIndex(where: { $0.host == body.host }) else {
                throw AtticError(.badRequest, "That short domain isn't set up.")
            }
            domains.insert(domains.remove(at: index), at: 0)
            await req.accounts.audit(user: context.user, action: "short_domain_default", detail: body.host ?? "", ip: req.clientIP)
        default:
            throw AtticError(.badRequest, "Unknown short link change.")
        }
        let saved = try await req.settings.update { $0.setShortLinkDomains(domains) }
        return try await Self.json(Self.shortLinkPanel(req, settings: saved))
    }

    // MARK: - Health

    @Sendable
    func health(req: Request) async throws -> Response {
        _ = try await Self.requireAdmin(req)
        let report = try await req.application.healthReport()
        var rows = report.helpers.map { TablePage.Row(cells: [$0.name, $0.state]) }
        rows += report.recentErrors.map { TablePage.Row(cells: ["Error", $0]) }
        return try Self.json(TablePage(
            heading: "Health",
            lede: "Attic \(report.version), running for \(Self.duration(report.uptimeSeconds)).",
            stats: [
                Stat(label: "Items", value: "\(report.itemCount)", detail: "files and folders"),
                Stat(label: "Last backup", value: report.lastBackupAt.map(Web.day) ?? "Never", detail: "of the index, nightly"),
                Stat(label: "Last full scan", value: report.lastReconcileAt.map(Web.day) ?? "Never", detail: "every 6 hours"),
            ],
            columns: ["Helper or event", "State"],
            rows: rows,
            empty: "No helpers running and no recent errors.",
        ))
    }
}
