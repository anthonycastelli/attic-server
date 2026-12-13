import AtticAPI
import Vapor

/// Server › Network: the wizard's away-from-home choices after setup, through the same
/// `RemoteAccess.apply`. Secrets go in and are sealed; the page never shows them again.
extension AdminWebController {
    struct NetworkStatus: Encodable {
        var title: String
        var detail: String
        var ok: Bool
        var icon: String
    }

    struct NetworkContext: Encodable {
        var title = "Network – Attic server"
        var section = "admin"
        var tab = "network"
        var user: Web.ShellUser
        var mode: String
        var status: NetworkStatus
        var canCheck: Bool
        var homeAddress: String
        var isLocal: Bool
        var cloudflareHost: String
        var hasCloudflareToken: Bool
        var tailnetName: String
        var hasTailscaleKey: Bool
        var proxyURL: String
        var events: [RemoteAccess.Event]
        var helperName: String
        var helperLog: [String]
        var saved: Bool
        var busy: Bool
        var error: String?
    }

    static func networkStatus(settings: ServerSettings, helpers: [String: HelperState]) -> NetworkStatus {
        func status(_ title: String, _ detail: String, ok: Bool) -> NetworkStatus {
            NetworkStatus(title: title, detail: detail, ok: ok, icon: ok ? "/icons.svg#check" : "/icons.svg#alert")
        }
        let remote = settings.remoteURL ?? ""
        switch RemoteAccess.mode(of: settings) {
        case .home:
            return status("Home only", "Attic isn't reachable away from home.", ok: true)
        case .ownProxy:
            return status("Through your proxy", "Away from home, apps reach Attic at \(remote).", ok: true)
        case .cloudflare:
            if let problem = settings.cloudflare?.lastCheckProblem {
                return status("Cloudflare Tunnel has a problem", problem, ok: false)
            }
            let state = helpers["cloudflared"] ?? .off
            return state == .running
                ? status("Connected through Cloudflare", "Away from home, apps reach Attic at \(remote).", ok: true)
                : status("Cloudflare Tunnel isn't connected", "The tunnel connector is \(state.rawValue). Away from home, apps can't reach \(remote).", ok: false)
        case .tailscale:
            let state = helpers["tailscaled"] ?? .off
            return state == .running
                ? status("On your tailnet", "Devices on your tailnet reach Attic at \(remote).", ok: true)
                : status("Tailscale isn't running", "Tailscale is \(state.rawValue). Devices on your tailnet can't reach \(remote).", ok: false)
        }
    }

    func networkContext(_ req: Request, saved: Bool = false, error: String? = nil) async throws -> NetworkContext {
        let (_, me, settings) = try await self.requireAdmin(req)
        let mode = RemoteAccess.mode(of: settings)
        let helper = mode == .cloudflare ? "cloudflared" : mode == .tailscale ? "tailscaled" : ""
        let log = req.application.remoteAccessLog
        return await NetworkContext(
            user: Web.shellUser(me),
            mode: mode.rawValue,
            status: Self.networkStatus(settings: settings, helpers: req.application.helpers.states()),
            canCheck: mode == .cloudflare || mode == .tailscale,
            homeAddress: settings.lanURL ?? "not set",
            isLocal: Web.isLocal(req),
            cloudflareHost: settings.cloudflare?.hostname ?? "",
            hasCloudflareToken: settings.cloudflare != nil,
            tailnetName: settings.tailscale.map { [$0.hostname, $0.tailnetName ?? ""].filter { !$0.isEmpty }.joined(separator: ".") } ?? "",
            hasTailscaleKey: settings.tailscale?.sealedAuthKey != nil,
            proxyURL: mode == .ownProxy ? (settings.remoteURL ?? "") : "",
            events: log.events,
            helperName: helper,
            helperLog: helper.isEmpty ? [] : RemoteAccess.helperLog(helper, app: req.application),
            saved: saved,
            busy: log.isBusy,
            error: error,
        )
    }

    @Sendable
    func network(req: Request) async throws -> View {
        try await req.view.render("admin-network", self.networkContext(req, saved: req.query[String.self, at: "saved"] != nil))
    }

    struct NetworkForm: Content {
        var remoteMode: String?
        var apiToken: String?
        var publicHostname: String?
        var authKey: String?
        var tailnetName: String?
        var remoteProxyURL: String?
    }

    @Sendable
    func saveNetwork(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, _) = try await self.requireAdmin(req)
        let form = try req.content.decode(NetworkForm.self)
        guard let mode = RemoteAccess.Mode(rawValue: form.remoteMode ?? "") else { throw Abort(.badRequest) }
        let choice = RemoteAccess.Choice(
            mode: mode, apiToken: form.apiToken, publicHostname: form.publicHostname,
            authKey: form.authKey, tailnetName: form.tailnetName, proxyURL: form.remoteProxyURL,
        )
        return try await self.runNetworkChange(req, context: context, action: "remote_access_changed", detail: mode.rawValue) { log in
            try await RemoteAccess.apply(choice, app: req.application, client: req.client, record: { await log.add($0) })
        }
    }

    /// Tests the current tunnel or tailnet again.
    @Sendable
    func checkNetwork(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, settings) = try await self.requireAdmin(req)
        return try await self.runNetworkChange(req, context: context, action: nil, detail: "") { log in
            switch RemoteAccess.mode(of: settings) {
            case .cloudflare:
                try? await req.application.syncHelpers()
                await log.add(await RemoteAccess.checkCloudflare(app: req.application, client: req.client))
            case .tailscale:
                try? await req.application.syncHelpers()
                await log.add([await RemoteAccess.tailscaleStatus(app: req.application)])
            case .home, .ownProxy:
                break
            }
        }
    }

    /// Runs one change at a time, and shows what it did on the page afterwards.
    func runNetworkChange(
        _ req: Request, context: AuthContext, action: String?, detail: String,
        _ body: (RemoteAccessLog) async throws -> Void,
    ) async throws -> Response {
        let log = req.application.remoteAccessLog
        guard await log.begin() else {
            return try await req.view.render("admin-network", self.networkContext(req, error: "Another network change is still running."))
                .encodeResponse(status: .conflict, for: req)
        }
        do {
            try await body(log)
            await log.end()
        } catch {
            await log.end()
            let reason = switch error {
            case let error as AtticError: error.reason
            case let error as CloudflareAPI.Failure: "Cloudflare: \(error.description)"
            // Anything else could carry a command line or a token: say less.
            default: "That didn't work. The log below shows how far it got."
            }
            return try await req.view.render("admin-network", self.networkContext(req, error: reason))
                .encodeResponse(status: .badRequest, for: req)
        }
        if let action {
            await req.accounts.audit(user: context.user, action: action, detail: detail, ip: req.clientIP)
        }
        return req.redirect(to: "/server/network?saved=1")
    }
}
