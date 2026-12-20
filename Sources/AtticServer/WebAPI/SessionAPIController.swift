import AtticAPI
import Fluent
import Vapor

/// The web app's session: who's signed in, signing in with a password (and a two-factor
/// code), and signing out. The session itself is the HttpOnly cookie set here; the app never
/// sees a token.
///
/// Everything is under `/api/v1/web`, so cookie-signed changes need `X-Attic-Web` (see
/// `AuthenticateMiddleware.allowsCookie`).
struct SessionAPIController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let web = routes.grouped("web")
        web.get("session", use: self.session)
        web.post("login", use: self.login)
        web.get("login", "code", use: self.codeStatus)
        web.post("login", "code", use: self.submitCode)
        web.post("logout", use: self.logout)
    }

    // MARK: Who's signed in

    struct ServerInfo: Content {
        var name: String
        var version: String
        var needsSetup: Bool
        var signIn: SignIn
        /// The newest release, when it's newer than this one: the sidebar's banner, for admins.
        var update: String?

        struct SignIn: Content {
            var google: Bool
            var appleOnWeb: Bool
        }
    }

    struct SessionUser: Content {
        var id: UUID
        var username: String
        var displayName: String
        var initials: String
        var isAdmin: Bool
        var usage: String
        var hasMeter: Bool
        var storagePercent: Int
        var storageLevel: String
        var storageWarning: String?
    }

    struct SessionResponse: Content {
        var server: ServerInfo
        var user: SessionUser?
    }

    /// The newest release's version when it's newer than the running one.
    static func availableUpdate(_ app: Application) async -> String? {
        guard let latest = await app.serverUpdates.latest,
              ReleaseVersion.isNewer(latest.version, than: app.attic.version) else { return nil }
        return latest.version
    }

    static func sessionUser(_ dto: UserDTO) -> SessionUser {
        let shell = Web.shellUser(dto)
        return SessionUser(
            id: dto.id, username: dto.username, displayName: dto.displayName, initials: shell.initials,
            isAdmin: shell.isAdmin, usage: shell.usage, hasMeter: shell.hasMeter, storagePercent: shell.storagePercent,
            storageLevel: shell.storageLevel, storageWarning: shell.storageWarning,
        )
    }

    @Sendable
    func session(req: Request) async throws -> Response {
        let settings = try await req.settings.current()
        let needsSetup = if settings.setupComplete { false } else { try await UserRecord.query(on: req.db).count() == 0 }
        let availability = settings.signInAvailability
        var user: SessionUser?
        if let context = req.authContext {
            user = try await Self.sessionUser(req.accounts.userDTO(context.user))
        }
        let body = SessionResponse(
            server: ServerInfo(
                name: settings.name, version: req.application.attic.version, needsSetup: needsSetup,
                signIn: .init(google: availability.google, appleOnWeb: availability.appleOnWeb),
                update: await Self.availableUpdate(req.application),
            ),
            user: user,
        )
        let response = try await body.encodeResponse(for: req)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    // MARK: Password and code

    struct LoginBody: Content {
        var username: String
        var password: String
        var next: String?
        var remember: Bool?
    }

    /// `signedIn` with where to go, or `needsCode` when two-factor is on (the pending
    /// sign-in is kept in a cookie for the code step).
    struct LoginResult: Content {
        var status: String
        var next: String?
    }

    @Sendable
    func login(req: Request) async throws -> Response {
        let body = try req.content.decode(LoginBody.self)
        let next = WebController.safeNext(body.next)
        let remember = body.remember ?? true
        do {
            let tokens = try await req.accounts.login(
                LoginRequest(username: body.username, password: body.password, deviceName: WebController.deviceName(req),
                             platform: .web, totpCode: nil),
                ip: req.clientIP,
            )
            let response = try await LoginResult(status: "signedIn", next: next).encodeResponse(for: req)
            WebController.setSession(tokens, remember: remember, on: response, req: req)
            return response
        } catch let error as AtticError where error.code == .twoFactorRequired {
            // Two-factor is asked for only once the password is right.
            guard let user = try await UserRecord.query(on: req.db)
                .filter(\.$username == Accounts.normalizedUsername(body.username)).first()
            else { throw error }
            let pending = try await req.application.signInTickets.holdForTwoFactor(
                .password(userID: user.requireID()), next: next, remember: remember)
            let response = try await LoginResult(status: "needsCode", next: nil).encodeResponse(for: req)
            WebController.setPendingCookie(pending, on: response, req: req)
            return response
        }
    }

    struct CodeStatus: Content {
        /// `pending` (ask for the code), `signedIn` (it already finished: go to `next`) or
        /// `expired` (start over).
        var status: String
        var next: String?
    }

    @Sendable
    func codeStatus(req: Request) async throws -> Response {
        let pending = req.cookies[WebController.pendingCookie(for: req)]?.string
        if let pending, let done = await req.application.signInTickets.finishedTwoFactor(pending) {
            let response = try await CodeStatus(status: "signedIn", next: done.next).encodeResponse(for: req)
            WebController.setSession(token: done.refreshToken, remember: done.remember, on: response, req: req)
            return response
        }
        if let pending, await req.application.signInTickets.isPending(pending) {
            return try await CodeStatus(status: "pending").encodeResponse(for: req)
        }
        return try await CodeStatus(status: "expired").encodeResponse(for: req)
    }

    struct CodeBody: Content {
        var code: String
    }

    @Sendable
    func submitCode(req: Request) async throws -> Response {
        let body = try req.content.decode(CodeBody.self)
        let pendingCookie = req.cookies[WebController.pendingCookie(for: req)]?.string
        if let pendingCookie, let done = await req.application.signInTickets.finishedTwoFactor(pendingCookie) {
            let response = try await LoginResult(status: "signedIn", next: done.next).encodeResponse(for: req)
            WebController.setSession(token: done.refreshToken, remember: done.remember, on: response, req: req)
            return response
        }
        guard let pending = pendingCookie, let entry = await req.application.signInTickets.pendingTwoFactor(pending) else {
            throw AtticError(.notAuthenticated, "That sign-in has expired. Sign in again.")
        }
        let code = body.code.filter { !$0.isWhitespace }
        let tokens: TokenResponse
        switch entry.who {
        case let .password(userID):
            tokens = try await req.accounts.finishPasswordSignIn(
                userID: userID, code: code, deviceName: WebController.deviceName(req), platform: .web, ip: req.clientIP)
        case let .identity(identityID):
            guard let record = try await IdentityRecord.query(on: req.db).filter(\.$id == identityID).with(\.$user).first()
            else { throw AtticError.unauthenticated }
            tokens = try await req.accounts.signIn(identity: record, totpCode: code, deviceName: WebController.deviceName(req),
                                                   platform: .web, ip: req.clientIP)
        }
        await req.application.signInTickets.finishPending(pending, refreshToken: tokens.refreshToken)
        let response = try await LoginResult(status: "signedIn", next: entry.next).encodeResponse(for: req)
        WebController.setSession(tokens, remember: entry.remember, on: response, req: req)
        return response
    }

    // MARK: Signing out

    @Sendable
    func logout(req: Request) async throws -> Response {
        if let context = req.authContext, context.platform == .web,
           let device = try await DeviceRecord.find(context.deviceID, on: req.db)
        {
            device.revokedAt = Date()
            try await device.update(on: req.db)
        }
        let response = Response(status: .noContent)
        Self.clearSession(on: response, req: req)
        return response
    }
}

extension SessionAPIController {
    /// Clears the session cookies on a sign-out response.
    static func clearSession(on response: Response, req: Request) {
        for name in [AuthenticateMiddleware.sessionCookie(for: req), AuthenticateMiddleware.legacySessionCookie] {
            response.cookies[name] = HTTPCookies.Value(string: "", expires: Date(timeIntervalSince1970: 0), maxAge: 0, path: "/",
                                                       isSecure: Web.isHTTPS(req))
        }
    }
}

extension SessionAPIController {
    /// A share link that needs a sign-in sends people to `/login?next=/files/<token>`, so apps
    /// drawing a preview of it see the sign-in page: it gets the generic private-link card.
    static let loginHead: SPA.HeadProvider = { req in
        guard req.url.path == "/login", let next = req.query[String.self, at: "next"],
              let token = WebController.shareToken(inPath: WebController.safeNext(next))
        else { return nil }
        let settings = try await req.settings.current()
        return LinkPreview.privateTags(token: token, base: LinkPreview.baseURL(settings, req: req), needsSignIn: true).html
    }
}
