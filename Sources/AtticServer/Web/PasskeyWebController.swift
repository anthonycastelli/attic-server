import AtticAPI
import Fluent
import Vapor
import WebAuthn

/// Passkeys on the web pages: signing in with one (on the sign-in page, on the two-factor
/// code page instead of the code, and in the apps' browser sheet), and adding and removing
/// them from Account. The browser does the ceremony; these routes hand out challenges and
/// check the answers.
///
/// The sign-in routes live under `/login` so they see the cookie of a sign-in that's
/// waiting for its code.
struct PasskeyWebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get("login", "passkey", use: self.appPage)
        routes.post("login", "passkey", "options", use: self.signInOptions)
        routes.post("login", "passkey", use: self.signIn)

        routes.post("account", "passkeys", "options", use: self.registrationOptions)
        routes.post("account", "passkeys", use: self.register)
        routes.post("account", "passkeys", ":passkeyID", "remove", use: self.remove)
    }

    /// Passkeys need a secure address with a name, and a server new enough to know them.
    static let unavailable = AtticError(.badRequest, "Passkeys work only on an https address with a name, such as attic.example.com.")

    // MARK: Signing in

    struct SignInBody: Content {
        var ticket: String
        var credential: AuthenticationCredential
        var next: String?
        var remember: Bool?
        /// Set by the apps' browser sheet: the PKCE challenge for the code handed back.
        var codeChallenge: String?
    }

    @Sendable
    func signInOptions(req: Request) async throws -> Response {
        try await Self.answering {
            guard let relyingParty = PasskeyRelyingParty(req) else { throw Self.unavailable }
            let settings = try await req.settings.current()
            let (ticket, options) = await req.accounts.beginPasskeySignIn(relyingParty: relyingParty, serverName: settings.name)
            return try Self.json(Options(ticket: ticket, publicKey: options))
        }
    }

    @Sendable
    func signIn(req: Request) async throws -> Response {
        try await Self.answering {
            guard let relyingParty = PasskeyRelyingParty(req) else { throw Self.unavailable }
            let body = try req.content.decode(SignInBody.self)
            let settings = try await req.settings.current()
            let (user, passkey) = try await req.accounts.verifyPasskeySignIn(
                ticket: body.ticket, credential: body.credential, relyingParty: relyingParty,
                serverName: settings.name, ip: req.clientIP,
            )

            // The apps' browser sheet: a one-time code for the app to trade for tokens.
            if let challenge = body.codeChallenge {
                guard challenge.count >= 43 else { throw Abort(.badRequest) }
                let code = await req.application.signInTickets.issueAppCode(.passkey(try passkey.requireID()), codeChallenge: challenge)
                return try Self.json(Redirect(redirect: SignInWebController.appCallback(["code": code])))
            }

            // From the code page: finish that sign-in, going where it was going.
            var next = WebController.safeNext(body.next)
            var remember = body.remember ?? true
            let pendingCookie = WebController.pendingCookie(for: req)
            var pending: String?
            if let token = req.cookies[pendingCookie]?.string,
               let entry = await req.application.signInTickets.pendingTwoFactor(token),
               try await Self.userID(of: entry.who, on: req.db) == user.requireID()
            {
                pending = token
                next = entry.next
                remember = entry.remember
            }
            let tokens = try await req.accounts.signIn(passkey: passkey, user: user, deviceName: WebController.deviceName(req),
                                                       platform: .web, ip: req.clientIP)
            if let pending { await req.application.signInTickets.finishPending(pending, refreshToken: tokens.refreshToken) }
            let response = try Self.json(Redirect(redirect: next))
            WebController.setSession(tokens, remember: remember, on: response, req: req)
            return response
        }
    }

    static func userID(of who: SignInTickets.PendingTwoFactor.Who, on db: any Database) async throws -> UUID? {
        switch who {
        case let .password(userID): userID
        case let .identity(identityID): try await IdentityRecord.find(identityID, on: db)?.$user.id
        }
    }

    struct AppPageContext: Encodable {
        var title = "Sign In With a Passkey – Attic"
        var serverName: String
        var codeChallenge: String
        var available: Bool
        var cancelURL: String
    }

    /// What the apps open in their browser sheet: one button that signs in with a passkey
    /// and sends the browser back to the app.
    @Sendable
    func appPage(req: Request) async throws -> Response {
        guard req.query[String.self, at: "intent"] == "app",
              let challenge = req.query[String.self, at: "code_challenge"], challenge.count >= 43
        else { return req.redirect(to: "/login") }
        let settings = try await req.settings.current()
        return try await WebController.uncached(req.view.render("login-passkey", AppPageContext(
            serverName: settings.name,
            codeChallenge: challenge,
            available: PasskeyRelyingParty(req) != nil,
            cancelURL: SignInWebController.appCallback(["cancelled": "1"]),
        )).encodeResponse(for: req))
    }

    // MARK: Account

    struct RegisterBody: Content {
        var ticket: String
        var credential: RegistrationCredential
    }

    /// Changes from Account come only from this site's own pages.
    static func checkSameSite(_ req: Request) throws {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site != "same-origin" { throw Abort(.forbidden) }
    }

    @Sendable
    func registrationOptions(req: Request) async throws -> Response {
        try Self.checkSameSite(req)
        let context = try Web.requireUser(req)
        return try await Self.answering {
            guard let relyingParty = PasskeyRelyingParty(req) else { throw Self.unavailable }
            let settings = try await req.settings.current()
            let (ticket, options, exclude) = try await req.accounts.beginPasskeyRegistration(
                for: context.user, relyingParty: relyingParty, serverName: settings.name)
            return try Self.json(Options(ticket: ticket, publicKey: options, exclude: exclude))
        }
    }

    @Sendable
    func register(req: Request) async throws -> Response {
        try Self.checkSameSite(req)
        let context = try Web.requireUser(req)
        return try await Self.answering {
            guard let relyingParty = PasskeyRelyingParty(req) else { throw Self.unavailable }
            let body = try req.content.decode(RegisterBody.self)
            let settings = try await req.settings.current()
            try await req.accounts.finishPasskeyRegistration(
                ticket: body.ticket, credential: body.credential, user: context.user, relyingParty: relyingParty,
                name: WebController.deviceName(req), serverName: settings.name, ip: req.clientIP,
            )
            return try Self.json(Redirect(redirect: "/account?passkey=added"))
        }
    }

    @Sendable
    func remove(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("passkeyID", as: UUID.self) else { throw Abort(.notFound) }
        do {
            try await req.accounts.removePasskey(id, from: context.user, ip: req.clientIP)
            return req.redirect(to: "/account?passkey=removed")
        } catch let error as AtticError {
            return req.redirect(to: "/account?error=" + (error.reason.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
    }

    // MARK: Answers

    struct Options<PublicKey: Encodable>: Encodable {
        var ticket: String
        var publicKey: PublicKey
        var exclude: [String]?
    }

    struct Redirect: Encodable {
        var redirect: String
    }

    struct Failure: Encodable {
        var reason: String
    }

    static func json(_ value: some Encodable, status: HTTPResponseStatus = .ok) throws -> Response {
        var headers = HTTPHeaders()
        headers.contentType = .json
        headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return Response(status: status, headers: headers, body: .init(data: try JSONEncoder().encode(value)))
    }

    /// The page's script shows `reason` when something goes wrong.
    static func answering(_ body: () async throws -> Response) async throws -> Response {
        do {
            return try await body()
        } catch let error as AtticError {
            return try self.json(Failure(reason: error.reason), status: error.status)
        } catch is DecodingError {
            return try self.json(Failure(reason: "The browser sent a passkey this server couldn't read. Try again."), status: .badRequest)
        }
    }
}
