import AtticAPI
import Fluent
import Vapor

/// Server › Settings: the choices the setup wizard made (name, time zone, storage defaults,
/// sharing, email), to change after setup. Network and Sign-in keep their own pages.
extension AdminWebController {
    struct SettingsContext: Encodable {
        var title = "Settings – Attic server"
        var section = "admin"
        var tab = "settings"
        var user: Web.ShellUser
        var form: SettingsForm
        var timeZones: [String]
        /// People whose quota is the current default, so a new default can carry them along.
        var onDefault: Int
        var currentDefault: String?
        var hasSMTPPassword: Bool
        var saved: Bool
        var error: String?
    }

    struct SettingsForm: Content {
        var name: String?
        var timeZone: String?
        var quota: String?
        var moveOnDefault: String?
        var versions: Int?
        var trashDays: Int?
        var links: String?
        var linkDays: Int?
        var maxLinkDays: Int?
        var mcp: String?
        var smtpHost: String?
        var smtpPort: Int?
        var smtpUser: String?
        var smtpPassword: String?
        var removeSMTPPassword: String?
        var smtpFrom: String?

        init(_ settings: ServerSettings) {
            self.name = settings.name
            self.timeZone = settings.timeZone
            self.quota = settings.defaultQuotaBytes.map(AdminWebController.quotaText) ?? ""
            self.moveOnDefault = "on"
            self.versions = settings.versionsToKeep
            self.trashDays = settings.trashDays
            self.links = settings.publicLinksEnabled ? "on" : nil
            self.linkDays = settings.defaultLinkExpiryDays
            self.maxLinkDays = settings.maxLinkExpiryDays
            self.mcp = settings.mcpEnabled ? "on" : nil
            self.smtpHost = settings.smtp?.host ?? ""
            self.smtpPort = settings.smtp?.port ?? 587
            self.smtpUser = settings.smtp?.username ?? ""
            self.smtpFrom = settings.smtp?.from ?? ""
        }
    }

    /// `1 TB` for a whole number of terabytes, else gigabytes: `200 GB`, `0.5 GB`.
    static func quotaText(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000_000, bytes % 1_000_000_000_000 == 0 { return "\(bytes / 1_000_000_000_000) TB" }
        return AdminPeopleController.gbString(bytes) + " GB"
    }

    /// Reads a quota like `200`, `200 GB`, `1 TB` or `1.5tb`; a bare number is gigabytes.
    /// Empty means no limit, returned as `.some(nil)`; anything else unreadable is `nil`.
    static func parseQuota(_ text: String) -> Int64?? {
        var rest = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        if rest.isEmpty { return .some(nil) }
        var scale = 1e9
        for (unit, factor) in [("tb", 1e12), ("gb", 1e9), ("t", 1e12), ("g", 1e9)] where rest.hasSuffix(unit) {
            rest = String(rest.dropLast(unit.count)).trimmingCharacters(in: .whitespaces)
            scale = factor
            break
        }
        guard let value = Double(rest), value > 0, value * scale < 1e18 else { return nil }
        return .some(Int64((value * scale).rounded()))
    }

    func settingsContext(_ req: Request, form: SettingsForm? = nil, saved: Bool = false, error: String? = nil) async throws -> SettingsContext {
        let (_, me, settings) = try await self.requireAdmin(req)
        let onDefault = try await Self.peopleOnDefault(settings.defaultQuotaBytes, on: req.db).count
        return SettingsContext(
            user: Web.shellUser(me),
            form: form ?? SettingsForm(settings),
            timeZones: SetupController.timeZones(saved: settings.timeZone).zones,
            onDefault: onDefault,
            currentDefault: settings.defaultQuotaBytes.map(Self.quotaText),
            hasSMTPPassword: settings.smtp?.sealedPassword != nil,
            saved: saved,
            error: error,
        )
    }

    /// Quotas are copied into each person when they're added, so "on the default" means a
    /// quota equal to it. With no default (no limit) nobody is moved: the owner has no limit
    /// either, and that wasn't a choice of default.
    static func peopleOnDefault(_ quota: Int64?, on db: any Database) async throws -> [UserRecord] {
        guard let quota else { return [] }
        return try await UserRecord.query(on: db).filter(\.$quotaBytes == quota).all()
    }

    @Sendable
    func settingsPage(req: Request) async throws -> View {
        try await req.view.render("admin-settings", self.settingsContext(req, saved: req.query[String.self, at: "saved"] != nil))
    }

    @Sendable
    func saveSettings(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, settings) = try await self.requireAdmin(req)
        let form = try req.content.decode(SettingsForm.self)
        func again(_ message: String) async throws -> Response {
            let response: Response = try await req.view.render("admin-settings", self.settingsContext(req, form: form, error: message)).encodeResponse(for: req)
            response.status = .badRequest
            return response
        }

        guard let quota = Self.parseQuota(form.quota ?? "") else {
            return try await again("Enter the default storage like 200 GB or 1 TB, or leave it empty for no limit.")
        }
        let maxLinkDays = min(max(form.maxLinkDays ?? settings.maxLinkExpiryDays, 0), 3650)
        let linkDays = form.linkDays ?? settings.defaultLinkExpiryDays
        guard linkDays >= 1, maxLinkDays == 0 || linkDays <= maxLinkDays else {
            return try await again("Links can't expire later than the longest a link can last (\(maxLinkDays) days).")
        }
        let host = (form.smtpHost ?? "").trimmingCharacters(in: .whitespaces)
        let from = (form.smtpFrom ?? "").trimmingCharacters(in: .whitespaces)
        if !host.isEmpty, !from.contains("@") {
            return try await again("Enter the address mail comes from, like attic@yourdomain.com.")
        }
        let password = (form.smtpPassword ?? "").isEmpty ? nil : try req.application.identity.seal(form.smtpPassword ?? "")

        let moved = form.moveOnDefault != nil && quota != settings.defaultQuotaBytes
            ? try await Self.peopleOnDefault(settings.defaultQuotaBytes, on: req.db)
            : []
        for person in moved {
            person.quotaBytes = quota
            try await person.save(on: req.db)
        }

        let name = (form.name ?? "").trimmingCharacters(in: .whitespaces)
        _ = try await req.settings.update {
            if !name.isEmpty { $0.name = String(name.prefix(60)) }
            if let zone = form.timeZone, TimeZone(identifier: zone) != nil { $0.timeZone = zone }
            $0.defaultQuotaBytes = quota
            $0.versionsToKeep = min(max(form.versions ?? $0.versionsToKeep, 0), 100)
            $0.trashDays = min(max(form.trashDays ?? $0.trashDays, 1), 365)
            $0.publicLinksEnabled = form.links != nil
            $0.maxLinkExpiryDays = maxLinkDays
            $0.defaultLinkExpiryDays = linkDays
            $0.mcpEnabled = form.mcp != nil
            if host.isEmpty {
                $0.smtp = nil
            } else {
                let kept = form.removeSMTPPassword != nil ? nil : $0.smtp?.sealedPassword
                $0.smtp = .init(
                    host: host, port: form.smtpPort ?? 587, username: form.smtpUser ?? "",
                    sealedPassword: password ?? kept, from: from, useTLS: $0.smtp?.useTLS ?? true,
                )
            }
        }
        let detail = moved.isEmpty ? "" : "default quota moved \(moved.count) people to \(quota.map(Self.quotaText) ?? "no limit")"
        await req.accounts.audit(user: context.user, action: "settings_changed", detail: detail, ip: req.clientIP)
        return req.redirect(to: "/server/settings?saved=1")
    }
}
