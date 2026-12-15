import AtticAPI
import Vapor

/// Server › Network: the wizard's away-from-home choices after setup, through the same
/// `RemoteAccess.apply`. Secrets go in and are sealed; the page never gets them back.
extension AdminWebAPIController {
    struct NetworkStatus: Encodable {
        var title: String
        var detail: String
        var ok: Bool
    }

    struct NetworkPage: Encodable {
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
        /// What the last change did, step by step.
        var events: [RemoteAccess.Event]
        var helperName: String
        var helperLog: [String]
        /// A change is still running.
        var busy: Bool
    }

    static func networkStatus(settings: ServerSettings, helpers: [String: HelperState]) -> NetworkStatus {
        let remote = settings.remoteURL ?? ""
        switch RemoteAccess.mode(of: settings) {
        case .home:
            return NetworkStatus(title: "Home only", detail: "Attic isn't reachable away from home.", ok: true)
        case .ownProxy:
            return NetworkStatus(title: "Through your proxy", detail: "Away from home, apps reach Attic at \(remote).", ok: true)
        case .cloudflare:
            if let problem = settings.cloudflare?.lastCheckProblem {
                return NetworkStatus(title: "Cloudflare Tunnel has a problem", detail: problem, ok: false)
            }
            let state = helpers["cloudflared"] ?? .off
            return state == .running
                ? NetworkStatus(title: "Connected through Cloudflare", detail: "Away from home, apps reach Attic at \(remote).", ok: true)
                : NetworkStatus(title: "Cloudflare Tunnel isn't connected",
                                detail: "The tunnel connector is \(state.rawValue). Away from home, apps can't reach \(remote).", ok: false)
        case .tailscale:
            let state = helpers["tailscaled"] ?? .off
            return state == .running
                ? NetworkStatus(title: "On your tailnet", detail: "Devices on your tailnet reach Attic at \(remote).", ok: true)
                : NetworkStatus(title: "Tailscale isn't running",
                                detail: "Tailscale is \(state.rawValue). Devices on your tailnet can't reach \(remote).", ok: false)
        }
    }

    static func networkPage(_ req: Request) async throws -> NetworkPage {
        let settings = try await req.settings.current()
        let mode = RemoteAccess.mode(of: settings)
        let helper = mode == .cloudflare ? "cloudflared" : mode == .tailscale ? "tailscaled" : ""
        let log = req.application.remoteAccessLog
        return await NetworkPage(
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
            busy: log.isBusy,
        )
    }

    @Sendable
    func network(req: Request) async throws -> Response {
        _ = try await Self.requireAdmin(req)
        return try await Self.json(Self.networkPage(req))
    }

    struct NetworkBody: Content {
        var remoteMode: String?
        /// Blank keeps the saved token.
        var apiToken: String?
        var publicHostname: String?
        /// Blank keeps the saved key.
        var authKey: String?
        var tailnetName: String?
        var remoteProxyURL: String?
    }

    @Sendable
    func saveNetwork(req: Request) async throws -> Response {
        let (context, _) = try await Self.requireAdmin(req)
        let body = try req.content.decode(NetworkBody.self)
        guard let mode = RemoteAccess.Mode(rawValue: body.remoteMode ?? "") else {
            throw AtticError(.badRequest, "Choose how Attic is reached away from home.")
        }
        let choice = RemoteAccess.Choice(
            mode: mode, apiToken: body.apiToken, publicHostname: body.publicHostname,
            authKey: body.authKey, tailnetName: body.tailnetName, proxyURL: body.remoteProxyURL,
        )
        return try await self.runNetworkChange(req, context: context, action: "remote_access_changed", detail: mode.rawValue) { log in
            try await RemoteAccess.apply(choice, app: req.application, client: req.client, record: { await log.add($0) })
        }
    }

    /// Tests the current tunnel or tailnet again.
    @Sendable
    func checkNetwork(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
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

    /// Runs one change at a time. Answers with the page, whose log shows what the change did;
    /// a failure answers with the reason, and the page (loaded again) shows how far it got.
    func runNetworkChange(
        _ req: Request, context: AuthContext, action: String?, detail: String,
        _ body: (RemoteAccessLog) async throws -> Void,
    ) async throws -> Response {
        let log = req.application.remoteAccessLog
        guard await log.begin() else {
            throw AtticError(.versionConflict, "Another network change is still running.")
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
            throw AtticError(.badRequest, reason)
        }
        if let action {
            await req.accounts.audit(user: context.user, action: action, detail: detail, ip: req.clientIP)
        }
        return try await Self.json(Self.networkPage(req))
    }
}
