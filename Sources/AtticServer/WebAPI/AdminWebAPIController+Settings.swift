import AtticAPI
import Fluent
import Vapor

/// Server › Settings, the choices the setup wizard made (name, time zone, storage defaults,
/// sharing, email), and Server › Sign-in, where Google and Apple are set up. Secrets go in
/// and are sealed; neither page gets them back.
extension AdminWebAPIController {
    // MARK: - Settings

    struct SettingsValues: Codable {
        var name: String
        var timeZone: String
        /// `200 GB`, `1 TB`, or empty for no limit.
        var quota: String
        var versions: Int
        var trashDays: Int
        var links: Bool
        var linkDays: Int
        var maxLinkDays: Int
        var mcp: Bool
        var smtpHost: String
        var smtpPort: Int
        var smtpUser: String
        var smtpFrom: String

        init(_ settings: ServerSettings) {
            self.name = settings.name
            self.timeZone = settings.timeZone
            self.quota = settings.defaultQuotaBytes.map(AdminWebAPIController.quotaText) ?? ""
            self.versions = settings.versionsToKeep
            self.trashDays = settings.trashDays
            self.links = settings.publicLinksEnabled
            self.linkDays = settings.defaultLinkExpiryDays
            self.maxLinkDays = settings.maxLinkExpiryDays
            self.mcp = settings.mcpEnabled
            self.smtpHost = settings.smtp?.host ?? ""
            self.smtpPort = settings.smtp?.port ?? 587
            self.smtpUser = settings.smtp?.username ?? ""
            self.smtpFrom = settings.smtp?.from ?? ""
        }
    }

    struct SettingsPage: Encodable {
        var values: SettingsValues
        var timeZones: [String]
        /// People whose quota is the current default, so a new default can carry them along.
        var onDefault: Int
        var currentDefault: String?
        var hasSMTPPassword: Bool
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

    /// Quotas are copied into each person when they're added, so "on the default" means a
    /// quota equal to it. With no default (no limit) nobody is moved: the owner has no limit
    /// either, and that wasn't a choice of default.
    static func peopleOnDefault(_ quota: Int64?, on db: any Database) async throws -> [UserRecord] {
        guard let quota else { return [] }
        return try await UserRecord.query(on: db).filter(\.$quotaBytes == quota).all()
    }

    static func settingsPage(_ req: Request, settings: ServerSettings) async throws -> SettingsPage {
        let onDefault = try await Self.peopleOnDefault(settings.defaultQuotaBytes, on: req.db).count
        return SettingsPage(
            values: SettingsValues(settings),
            timeZones: SetupController.timeZones(saved: settings.timeZone).zones,
            onDefault: onDefault,
            currentDefault: settings.defaultQuotaBytes.map(Self.quotaText),
            hasSMTPPassword: settings.smtp?.sealedPassword != nil,
        )
    }

    @Sendable
    func settings(req: Request) async throws -> Response {
        let (_, settings) = try await Self.requireAdmin(req)
        return try await Self.json(Self.settingsPage(req, settings: settings))
    }

    struct SettingsBody: Content {
        var name: String?
        var timeZone: String?
        var quota: String?
        /// Also move the people on the current default to the new one.
        var moveOnDefault: Bool?
        var versions: Int?
        var trashDays: Int?
        var links: Bool?
        var linkDays: Int?
        var maxLinkDays: Int?
        var mcp: Bool?
        var smtpHost: String?
        var smtpPort: Int?
        var smtpUser: String?
        /// Blank keeps the saved one.
        var smtpPassword: String?
        var removeSMTPPassword: Bool?
        var smtpFrom: String?
    }

    @Sendable
    func saveSettings(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let body = try req.content.decode(SettingsBody.self)
        guard let quota = Self.parseQuota(body.quota ?? "") else {
            throw AtticError(.badRequest, "Enter the default storage like 200 GB or 1 TB, or leave it empty for no limit.")
        }
        let maxLinkDays = min(max(body.maxLinkDays ?? settings.maxLinkExpiryDays, 0), 3650)
        let linkDays = body.linkDays ?? settings.defaultLinkExpiryDays
        guard linkDays >= 1, maxLinkDays == 0 || linkDays <= maxLinkDays else {
            throw AtticError(.badRequest, "Links can't expire later than the longest a link can last (\(maxLinkDays) days).")
        }
        let host = (body.smtpHost ?? "").trimmingCharacters(in: .whitespaces)
        let from = (body.smtpFrom ?? "").trimmingCharacters(in: .whitespaces)
        if !host.isEmpty, !from.contains("@") {
            throw AtticError(.badRequest, "Enter the address mail comes from, like attic@yourdomain.com.")
        }
        let password = (body.smtpPassword ?? "").isEmpty ? nil : try req.application.identity.seal(body.smtpPassword ?? "")

        let moved = body.moveOnDefault == true && quota != settings.defaultQuotaBytes
            ? try await Self.peopleOnDefault(settings.defaultQuotaBytes, on: req.db)
            : []
        for person in moved {
            person.quotaBytes = quota
            try await person.save(on: req.db)
        }

        let name = (body.name ?? "").trimmingCharacters(in: .whitespaces)
        let saved = try await req.settings.update {
            if !name.isEmpty { $0.name = String(name.prefix(60)) }
            if let zone = body.timeZone, TimeZone(identifier: zone) != nil { $0.timeZone = zone }
            $0.defaultQuotaBytes = quota
            $0.versionsToKeep = min(max(body.versions ?? $0.versionsToKeep, 0), 100)
            $0.trashDays = min(max(body.trashDays ?? $0.trashDays, 1), 365)
            $0.publicLinksEnabled = body.links ?? $0.publicLinksEnabled
            $0.maxLinkExpiryDays = maxLinkDays
            $0.defaultLinkExpiryDays = linkDays
            $0.mcpEnabled = body.mcp ?? $0.mcpEnabled
            if host.isEmpty {
                $0.smtp = nil
            } else {
                let kept = body.removeSMTPPassword == true ? nil : $0.smtp?.sealedPassword
                $0.smtp = .init(
                    host: host, port: body.smtpPort ?? 587, username: body.smtpUser ?? "",
                    sealedPassword: password ?? kept, from: from, useTLS: $0.smtp?.useTLS ?? true,
                )
            }
        }
        let detail = moved.isEmpty ? "" : "default quota moved \(moved.count) people to \(quota.map(Self.quotaText) ?? "no limit")"
        await req.accounts.audit(user: context.user, action: "settings_changed", detail: detail, ip: req.clientIP)
        return try await Self.json(Self.settingsPage(req, settings: saved))
    }

    // MARK: - Sign-in

    struct SignInPage: Encodable {
        var appleInApps: Bool
        var appleServicesID: String
        var googleClientID: String
        var hasGoogleSecret: Bool
        var baseURL: String?
        var googleRedirect: String?
        var appleRedirect: String?
        var appleDomain: String?
    }

    static func signInPage(_ settings: ServerSettings) -> SignInPage {
        let signIn = settings.signIn ?? ServerSettings.SignInSettings()
        let base = settings.signInBaseURL
        return SignInPage(
            appleInApps: signIn.appleInApps,
            appleServicesID: signIn.appleServicesID ?? "",
            googleClientID: signIn.googleClientID ?? "",
            hasGoogleSecret: signIn.sealedGoogleClientSecret != nil,
            baseURL: base?.absoluteString,
            googleRedirect: base?.appending(path: "auth/google/callback").absoluteString,
            appleRedirect: base?.appending(path: "auth/apple/callback").absoluteString,
            appleDomain: base?.host(),
        )
    }

    @Sendable
    func signIn(req: Request) async throws -> Response {
        let (_, settings) = try await Self.requireAdmin(req)
        return try Self.json(Self.signInPage(settings))
    }

    struct SignInBody: Content {
        var appleInApps: Bool?
        var appleServicesID: String?
        var googleClientID: String?
        /// Blank keeps the saved one.
        var googleClientSecret: String?
        var removeGoogleSecret: Bool?
    }

    @Sendable
    func saveSignIn(req: Request) async throws -> Response {
        let (context, _) = try await Self.requireAdmin(req)
        let body = try req.content.decode(SignInBody.self)
        let trimmed = { (value: String?) -> String? in
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        let sealed = try trimmed(body.googleClientSecret).map { try req.application.identity.seal($0) }
        let saved = try await req.settings.update { settings in
            var signIn = settings.signIn ?? ServerSettings.SignInSettings()
            signIn.appleInApps = body.appleInApps ?? false
            signIn.appleServicesID = trimmed(body.appleServicesID)
            signIn.googleClientID = trimmed(body.googleClientID)
            if let sealed { signIn.sealedGoogleClientSecret = sealed }
            if body.removeGoogleSecret == true || signIn.googleClientID == nil { signIn.sealedGoogleClientSecret = nil }
            settings.signIn = signIn
        }
        await req.accounts.audit(user: context.user, action: "sign_in_settings_changed", detail: "", ip: req.clientIP)
        return try Self.json(Self.signInPage(saved))
    }
}
