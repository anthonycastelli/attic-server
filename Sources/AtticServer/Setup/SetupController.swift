import AtticAPI
import Crypto
import Fluent
import Vapor

/// The first-run wizard at `/setup`: nine steps from the setup token to a running server.
/// Reachable only from the home network, only until it finishes, and only with the token
/// printed in the container log. The steps and the rules for reaching them live here; the
/// pages are the web app's, and `SetupWebAPIController` answers them.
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

    /// The wizard's pages are the web app's (`/setup`, `/setup/:step`, `/setup/restore`),
    /// backed by `SetupWebAPIController`. Only the settings backup stays here: it's a file.
    func boot(routes: any RoutesBuilder) throws {
        routes.grouped("setup").get("settings.json", use: self.settingsBackup)
    }

    // MARK: Access

    static func proof(_ token: String, key: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(("setup:" + token).utf8), using: SymmetricKey(data: key))
        return Data(mac).base64EncodedString()
    }

    /// The cookie that unlocks the wizard once the setup token was entered. It goes to the
    /// wizard's API (`/api/v1/web/setup`) and the settings backup (`/setup`), so it's for "/".
    static func unlockCookie(_ req: Request, token: String, sameSite: HTTPCookies.SameSitePolicy) -> HTTPCookies.Value {
        HTTPCookies.Value(
            string: self.proof(token, key: req.application.identity.signingKeyData),
            maxAge: Int(SetupToken.lifetime), path: "/", isSecure: Web.isHTTPS(req), isHTTPOnly: true, sameSite: sameSite,
        )
    }

    static let expiredCookie = HTTPCookies.Value(string: "", expires: Date(timeIntervalSince1970: 0), maxAge: 0, path: "/")

    /// Throws unless this request may use the wizard: 410 once setup is finished, 404 away
    /// from home, 401 without the setup cookie (every step but unlock), and 403 for a change
    /// sent without `X-Attic-Web` (another site can make a browser send the cookie, but not
    /// that header).
    static func guardAccess(_ req: Request, unlocked: Bool = true) async throws {
        guard try await req.application.isInSetupMode() else { throw Abort(.gone, reason: "Setup is finished.") }
        guard Web.isLocal(req) || req.application.attic.isDevelopment || req.application.attic.isTesting else {
            throw Abort(.notFound)
        }
        if req.method != .GET, req.method != .HEAD, req.headers.first(name: "X-Attic-Web") != "1" {
            throw AtticError(.forbidden, "Setup only takes changes from Attic's own pages.")
        }
        guard unlocked else { return }
        let token = await req.application.setupToken.token
        guard let token, req.cookies[Self.cookieName]?.string == Self.proof(token, key: req.application.identity.signingKeyData) else {
            throw AtticError(.notAuthenticated, "Unlock setup with the setup token first.")
        }
    }

    /// A folder Attic keeps things in, named as it is on the NAS.
    struct Folder: Content {
        var name: String
        var path: String
        var holds: String
    }

    struct Invite: Content {
        var name: String
        var username: String
        var code: String
        var link: String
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

    /// The wizard's address for the step after `step`.
    static func next(after step: String) -> String {
        guard let index = Self.steps.firstIndex(where: { $0.id == step }), index + 1 < Self.steps.count else { return "/setup/complete" }
        return "/setup/\(Self.steps[index + 1].id)"
    }

    /// True for a name the server can go by at home: `something.local`.
    static func isLocalName(_ name: String) -> Bool {
        name.hasSuffix(".local") && name.count > 6 && name.dropLast(6).allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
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
        try await Self.guardAccess(req)
        let settings = try await req.settings.current()
        let response = Response(status: .ok)
        try response.content.encode(settings, as: .json)
        response.headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"attic-settings.json\"")
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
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
