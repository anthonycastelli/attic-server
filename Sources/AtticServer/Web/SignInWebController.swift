import AtticAPI
import Fluent
import Vapor

/// Google and Apple sign-in through a browser: for the web pages, for the apps' browser
/// sheet, and for connecting a provider account to the signed-in one. Also the Account page
/// that lists connected accounts, and Server › Sign-in where the owner sets the providers up.
struct SignInWebController: RouteCollection {
    /// Ties a provider's callback to the browser that started the sign-in.
    static let bindingCookie = "attic_signin"

    func boot(routes: any RoutesBuilder) throws {
        let auth = routes.grouped("auth")
        // Spelled out: the router doesn't fall back from `google/…` to a `:provider` parameter.
        auth.get("google", "start") { req in try await self.start(req: req, provider: .google) }
        auth.get("apple", "start") { req in try await self.start(req: req, provider: .apple) }
        auth.get("google", "callback", use: self.googleCallback)
        auth.post("apple", "callback", use: self.appleCallback)

        routes.get("account", use: self.account)
        routes.post("account", "short-links", use: self.saveShortLinkChoice)
        routes.post("account", "link-expiry", use: self.saveLinkExpiry)
        routes.post("account", "identities", ":identityID", "remove", use: self.removeIdentity)

        routes.get("server", "sign-in", use: self.adminPage)
        routes.post("server", "sign-in", use: self.saveAdmin)
    }

    // MARK: Starting

    func start(req: Request, provider: SignInProvider) async throws -> Response {
        let settings = try await req.settings.current()
        let availability = settings.signInAvailability
        let available = provider == .apple ? availability.appleOnWeb : availability.google
        guard available, let base = availability.baseURL else {
            return try await self.failure(req, intent: req.query[String.self, at: "intent"] == "app" ? .app(codeChallenge: "") : nil,
                                          message: "\(Self.name(provider)) sign-in isn't set up on this server.")
        }
        // Providers send people back to the public address, and the cookie below has to be
        // on that host: start there.
        if let host = req.headers.first(name: .host), host != Self.hostHeader(base) {
            var url = base.appending(path: "auth/\(provider.rawValue)/start")
            if let query = req.url.query { url = URL(string: url.absoluteString + "?" + query) ?? url }
            return req.redirect(to: url.absoluteString)
        }

        let intent: SignInTickets.Intent
        if let ticket = req.query[String.self, at: "ticket"] {
            guard let userID = await req.application.signInTickets.takeLinkStart(ticket) else {
                return try await self.failure(req, intent: .linkApp(userID: UUID()), message: "That link has expired. Try again from the app.")
            }
            intent = .linkApp(userID: userID)
        } else if req.query[String.self, at: "intent"] == "app" {
            guard let challenge = req.query[String.self, at: "code_challenge"], challenge.count >= 43 else { throw Abort(.badRequest) }
            intent = .app(codeChallenge: challenge)
        } else if req.query[String.self, at: "intent"] == "link" {
            guard let context = req.authContext, context.platform == .web else {
                return req.redirect(to: "/login?next=%2Faccount")
            }
            intent = .linkWeb(userID: context.userID)
        } else {
            intent = .web(next: WebController.safeNext(req.query[String.self, at: "next"]))
        }

        let binding = RandomToken.make()
        let verifier = RandomToken.make() + RandomToken.make()
        let nonce = RandomToken.make()
        let state = await req.application.signInTickets.start(.init(
            provider: provider, intent: intent, nonce: nonce, codeVerifier: verifier, browserBinding: binding,
            expires: Date().addingTimeInterval(SignInTickets.authorizationLifetime),
        ))
        let redirectURI = base.appending(path: "auth/\(provider.rawValue)/callback").absoluteString
        var components: URLComponents
        switch provider {
        case .google:
            components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: settings.signIn?.googleClientID),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: "openid email"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "nonce", value: nonce),
                URLQueryItem(name: "code_challenge", value: SignInConfig.codeChallenge(for: verifier)),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "prompt", value: "select_account"),
            ]
        case .apple:
            components = URLComponents(string: "https://appleid.apple.com/auth/authorize")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: settings.signIn?.appleServicesID),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code id_token"),
                URLQueryItem(name: "response_mode", value: "form_post"),
                URLQueryItem(name: "scope", value: "email"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "nonce", value: nonce),
            ]
        }
        let response = req.redirect(to: components.url!.absoluteString)
        // Apple comes back with a cross-site POST, which only carries SameSite=None cookies.
        // SameSite=None needs Secure, which a browser only keeps over HTTPS.
        let secure = Web.isHTTPS(req)
        response.cookies[Self.bindingCookie] = HTTPCookies.Value(
            string: binding, maxAge: Int(SignInTickets.authorizationLifetime), path: "/auth",
            isSecure: secure, isHTTPOnly: true, sameSite: secure ? HTTPCookies.SameSitePolicy.none : .lax,
        )
        return response
    }

    static func hostHeader(_ url: URL) -> String {
        guard let host = url.host() else { return "" }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    static func name(_ provider: SignInProvider) -> String {
        provider == .apple ? "Apple" : "Google"
    }

    // MARK: Coming back

    struct GoogleCallback: Content {
        var state: String?
        var code: String?
        var error: String?
    }

    struct AppleCallback: Content {
        var state: String?
        var id_token: String?
        var error: String?
    }

    @Sendable
    func googleCallback(req: Request) async throws -> Response {
        let query = try req.query.decode(GoogleCallback.self)
        return try await self.complete(req, provider: .google, state: query.state, error: query.error) { authorization in
            guard let code = query.code else { throw AtticError(.badRequest, "Google didn't send a sign-in code.") }
            let settings = try await req.settings.current()
            guard let clientID = settings.signIn?.googleClientID, let sealed = settings.signIn?.sealedGoogleClientSecret,
                  let base = settings.signInAvailability.baseURL
            else { throw AtticError(.forbidden, "Google sign-in isn't set up on this server.") }
            let secret = try req.application.identity.open(sealed)
            return try await req.application.identityVerifier.google(
                code, authorization.codeVerifier, base.appending(path: "auth/google/callback").absoluteString, clientID, secret, req,
            )
        }
    }

    @Sendable
    func appleCallback(req: Request) async throws -> Response {
        let form = try req.content.decode(AppleCallback.self)
        return try await self.complete(req, provider: .apple, state: form.state, error: form.error) { _ in
            guard let token = form.id_token else { throw AtticError(.badRequest, "Apple didn't send a sign-in token.") }
            let settings = try await req.settings.current()
            guard let servicesID = settings.signIn?.appleServicesID, !servicesID.isEmpty else {
                throw AtticError(.forbidden, "Sign in with Apple isn't set up for the web on this server.")
            }
            return try await req.application.identityVerifier.apple(token, [servicesID], req)
        }
    }

    /// The shared second half: checks the state, the browser and the nonce, then signs in,
    /// hands an app its code, or connects the account.
    func complete(
        _ req: Request,
        provider: SignInProvider,
        state: String?,
        error: String?,
        verify: (SignInTickets.Authorization) async throws -> VerifiedIdentity,
    ) async throws -> Response {
        guard let state, let authorization = await req.application.signInTickets.finish(state: state),
              authorization.provider == provider
        else {
            return try await self.failure(req, intent: nil, message: "That sign-in has expired. Try again.")
        }
        guard let binding = authorization.browserBinding, req.cookies[Self.bindingCookie]?.string == binding else {
            return try await self.failure(req, intent: authorization.intent,
                                          message: "That sign-in was started in a different browser. Try again.")
        }
        if error != nil {
            return try await self.failure(req, intent: authorization.intent, message: nil)
        }
        do {
            let identity = try await verify(authorization)
            guard identity.nonce == authorization.nonce else {
                throw AtticError(.notAuthenticated, "\(Self.name(provider)) didn't confirm that sign-in. Try again.")
            }
            let response = try await self.finish(req, identity: identity, intent: authorization.intent)
            response.cookies[Self.bindingCookie] = HTTPCookies.Value(string: "", expires: Date(timeIntervalSince1970: 0), maxAge: 0, path: "/auth")
            return response
        } catch let error as AtticError {
            return try await self.failure(req, intent: authorization.intent, message: error.reason)
        }
    }

    func finish(_ req: Request, identity: VerifiedIdentity, intent: SignInTickets.Intent) async throws -> Response {
        switch intent {
        case let .web(next):
            let (_, record) = try await req.accounts.linkedUser(identity)
            return try await self.signInToWeb(req, record: record, code: nil, next: next)
        case let .app(challenge):
            let (user, record) = try await req.accounts.linkedUser(identity)
            guard user.status == .active else {
                throw AtticError(.forbidden, "This account is turned off. Ask the person who runs your Attic.")
            }
            let code = await req.application.signInTickets.issueAppCode(identityID: try record.requireID(), codeChallenge: challenge)
            return req.redirect(to: Self.appCallback(["code": code]))
        case let .linkWeb(userID):
            guard let user = try await UserRecord.find(userID, on: req.db) else { throw AtticError.unauthenticated }
            try await req.accounts.link(identity, to: user, ip: req.clientIP)
            return req.redirect(to: "/account?connected=\(identity.provider.rawValue)")
        case let .linkApp(userID):
            guard let user = try await UserRecord.find(userID, on: req.db) else { throw AtticError.unauthenticated }
            try await req.accounts.link(identity, to: user, ip: req.clientIP)
            return req.redirect(to: Self.appCallback(["linked": identity.provider.rawValue]))
        }
    }

    func signInToWeb(_ req: Request, record: IdentityRecord, code: String?, next: String) async throws -> Response {
        do {
            let tokens = try await req.accounts.signIn(identity: record, totpCode: code, deviceName: WebController.deviceName(req),
                                                       platform: .web, ip: req.clientIP)
            let response = req.redirect(to: next)
            WebController.setSession(tokens, remember: true, on: response, req: req)
            return response
        } catch let error as AtticError where error.code == .twoFactorRequired {
            let pending = await req.application.signInTickets.holdForTwoFactor(.identity(try record.requireID()), next: next, remember: true)
            return WebController.askForCode(pending, req: req)
        }
    }

    static func appCallback(_ items: [String: String]) -> String {
        var components = URLComponents()
        components.scheme = BrowserSignIn.callbackScheme
        components.host = BrowserSignIn.callbackHost
        components.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.string ?? "attic://auth"
    }

    /// Where a failed or cancelled sign-in lands: back in the app, on the Account page, or
    /// on the sign-in page with the reason.
    func failure(_ req: Request, intent: SignInTickets.Intent?, message: String?) async throws -> Response {
        switch intent {
        case .app, .linkApp:
            return req.redirect(to: Self.appCallback(message.map { ["error": $0] } ?? ["cancelled": "1"]))
        case .linkWeb:
            let query = message.flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }.map { "?error=\($0)" } ?? ""
            return req.redirect(to: "/account" + query)
        case let .web(next):
            return try await self.loginPage(req, next: next, error: message)
        case nil:
            return try await self.loginPage(req, next: "/browse", error: message)
        }
    }

    /// Back to the sign-in screen with the reason, which the app shows.
    func loginPage(_ req: Request, next: String, error: String?) async throws -> Response {
        var query = "next=" + (next.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "%2Fbrowse")
        if let error { query += "&error=" + (error.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }
        return WebController.uncached(req.redirect(to: "/login?" + query))
    }

    // MARK: Account

    struct IdentityRow: Encodable {
        var id: UUID
        var provider: String
        var email: String
        var connected: String
        var lastUsed: String
    }

    struct AccountContext: Encodable {
        var title = "Account – Attic"
        var section = "account"
        var user: Web.ShellUser
        var displayName: String
        var username: String
        var identities: [IdentityRow]
        var canConnectApple: Bool
        var canConnectGoogle: Bool
        var setUpHint: Bool
        var passkeys: [PasskeyRow]
        /// False on an address browsers won't use passkeys on, such as http or an IP address.
        var passkeysAvailable: Bool
        var shortLinks: [ShortLinkOption]
        var linkExpiry: [LinkExpiryOption]
        var linkExpiryLimit: Int
        var notice: String?
        var error: String?
    }

    struct PasskeyRow: Encodable {
        var id: UUID
        var name: String
        var address: String
        var added: String
        var lastUsed: String
    }

    struct ShortLinkOption: Encodable {
        var value: String
        var title: String
        var example: String
        var selected: Bool
    }

    struct LinkExpiryOption: Encodable {
        var value: Int
        var title: String
        var selected: Bool
        /// Longer than the admin allows.
        var disabled: Bool
    }

    /// 30, 60 or 90 days, or never: the same choice as Settings › Account in the apps.
    static func linkExpiryOptions(_ preferences: LinkPreferencesDTO) -> [LinkExpiryOption] {
        LinkPreferencesDTO.choices.map { days in
            LinkExpiryOption(
                value: days,
                title: days == 0 ? "Never" : "After \(days) days",
                selected: days == preferences.publicLinkExpiryDays,
                disabled: !preferences.allows(days),
            )
        }
    }

    /// One choice per short domain, then Off. Empty without short domains or remote access.
    static func shortLinkOptions(settings: ServerSettings, choice: String?) -> [ShortLinkOption] {
        guard let remote = settings.remoteBaseURL, !settings.shortLinkDomains.isEmpty else { return [] }
        let current = settings.shortLinkBaseURL(choice: choice)?.host()
        var options = settings.shortLinkDomains.enumerated().map { index, domain in
            ShortLinkOption(
                value: domain.host,
                title: index == 0 ? "\(domain.host) (the server's default)" : domain.host,
                example: "https://\(domain.host)/abc123",
                selected: current == domain.host,
            )
        }
        options.append(ShortLinkOption(
            value: ShortLinks.off,
            title: "Off",
            example: remote.appending(path: "files/…").absoluteString.removingPercentEncoding ?? "",
            selected: current == nil,
        ))
        return options
    }

    @Sendable
    func account(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let settings = try await req.settings.current()
        let availability = settings.signInAvailability
        let identities = try await req.accounts.identities(of: context.userID)
        let rows = identities.map { identity in
            IdentityRow(
                id: identity.id,
                provider: Self.name(identity.provider),
                email: identity.email ?? "",
                connected: Web.day(identity.createdAt),
                lastUsed: identity.lastUsedAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Not yet",
            )
        }
        let passkeys = try await req.accounts.passkeys(of: context.userID).map { passkey in
            PasskeyRow(
                id: try passkey.requireID(),
                name: passkey.name,
                address: passkey.relyingPartyID,
                added: passkey.createdAt.map(Web.day) ?? "",
                lastUsed: passkey.lastUsedAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Not yet",
            )
        }
        let connected = req.query[String.self, at: "connected"].flatMap(SignInProvider.init(rawValue:))
        let preferences = LinkPreferences.dto(for: context.user, settings: settings)
        let passkeyNotice: String? = switch req.query[String.self, at: "passkey"] {
        case "added": "Passkey added. Use it to sign in at this address, with no authenticator code."
        case "removed": "Passkey removed."
        default: nil
        }
        return try await req.view.render("account", AccountContext(
            user: Web.shellUser(req.accounts.userDTO(context.user)),
            displayName: context.user.displayName,
            username: context.user.username,
            identities: rows,
            canConnectApple: availability.appleOnWeb && !identities.contains { $0.provider == .apple },
            canConnectGoogle: availability.google && !identities.contains { $0.provider == .google },
            setUpHint: !availability.appleOnWeb && !availability.google,
            passkeys: passkeys,
            passkeysAvailable: PasskeyRelyingParty(req) != nil,
            shortLinks: Self.shortLinkOptions(settings: settings, choice: context.user.shortLinkDomain),
            linkExpiry: Self.linkExpiryOptions(preferences),
            linkExpiryLimit: settings.maxLinkExpiryDays,
            notice: req.query[String.self, at: "saved"] != nil ? "Saved. Your links use it from now on, old ones included."
                : req.query[String.self, at: "expirySaved"] != nil ? "Saved. New public links use it; links you've already made keep their dates."
                : connected.map { "\(Self.name($0)) is connected. You can use it to sign in from now on." } ?? passkeyNotice,
            error: req.query[String.self, at: "error"],
        ))
    }

    struct ShortLinkChoiceForm: Content {
        var choice: String
    }

    @Sendable
    func saveShortLinkChoice(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let context = try Web.requireUser(req)
        let form = try req.content.decode(ShortLinkChoiceForm.self)
        let settings = try await req.settings.current()
        guard form.choice == ShortLinks.off || settings.shortLinkDomains.contains(where: { $0.host == form.choice }) else {
            throw Abort(.badRequest)
        }
        guard let user = try await UserRecord.find(context.userID, on: req.db) else { throw Abort(.notFound) }
        user.shortLinkDomain = form.choice
        try await user.update(on: req.db)
        await req.accounts.audit(user: user, action: "short_domain_chosen", detail: form.choice, ip: req.clientIP)
        return req.redirect(to: "/account?saved=1")
    }

    struct LinkExpiryForm: Content {
        var days: Int
    }

    /// The web side of Settings › Account › Public links expire, stored on the person.
    @Sendable
    func saveLinkExpiry(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let context = try Web.requireUser(req)
        let form = try req.content.decode(LinkExpiryForm.self)
        guard LinkPreferencesDTO.choices.contains(form.days) else { throw Abort(.badRequest) }
        guard let user = try await UserRecord.find(context.userID, on: req.db) else { throw Abort(.notFound) }
        user.publicLinkExpiryDays = form.days
        try await user.update(on: req.db)
        let detail = form.days == 0 ? "never" : "\(form.days) days"
        await req.accounts.audit(user: user, action: "link_expiry_changed", detail: detail, ip: req.clientIP)
        return req.redirect(to: "/account?expirySaved=1")
    }

    @Sendable
    func removeIdentity(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("identityID", as: UUID.self) else { throw Abort(.notFound) }
        do {
            try await req.accounts.unlink(id, from: context.user, ip: req.clientIP)
            return req.redirect(to: "/account")
        } catch let error as AtticError {
            return req.redirect(to: "/account?error=" + (error.reason.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
    }

    // MARK: Server › Sign-in

    struct AdminContext: Encodable {
        var title = "Sign-in – Attic server"
        var section = "admin"
        var tab = "sign-in"
        var user: Web.ShellUser
        var appleInApps: Bool
        var appleServicesID: String
        var googleClientID: String
        var hasGoogleSecret: Bool
        var baseURL: String?
        var googleRedirect: String?
        var appleRedirect: String?
        var appleDomain: String?
        var saved: Bool
        var error: String?
    }

    func requireAdmin(_ req: Request) async throws -> (AuthContext, ServerSettings) {
        let context = try Web.requireUser(req)
        guard context.user.role.isAdmin else { throw Abort(.forbidden) }
        let settings = try await req.settings.current()
        guard Web.isLocal(req) || settings.remoteAdminAllowed else { throw Abort(.notFound) }
        return (context, settings)
    }

    @Sendable
    func adminPage(req: Request) async throws -> View {
        let (context, settings) = try await self.requireAdmin(req)
        return try await self.renderAdmin(req, context: context, settings: settings, saved: req.query[String.self, at: "saved"] != nil, error: nil)
    }

    func renderAdmin(_ req: Request, context: AuthContext, settings: ServerSettings, saved: Bool, error: String?) async throws -> View {
        let signIn = settings.signIn ?? ServerSettings.SignInSettings()
        let base = settings.signInBaseURL
        return try await req.view.render("admin-sign-in", AdminContext(
            user: Web.shellUser(req.accounts.userDTO(context.user)),
            appleInApps: signIn.appleInApps,
            appleServicesID: signIn.appleServicesID ?? "",
            googleClientID: signIn.googleClientID ?? "",
            hasGoogleSecret: signIn.sealedGoogleClientSecret != nil,
            baseURL: base?.absoluteString,
            googleRedirect: base?.appending(path: "auth/google/callback").absoluteString,
            appleRedirect: base?.appending(path: "auth/apple/callback").absoluteString,
            appleDomain: base?.host(),
            saved: saved,
            error: error,
        ))
    }

    struct AdminForm: Content {
        var appleInApps: String?
        var appleServicesID: String?
        var googleClientID: String?
        var googleClientSecret: String?
        var removeGoogleSecret: String?
    }

    @Sendable
    func saveAdmin(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _) = try await self.requireAdmin(req)
        let form = try req.content.decode(AdminForm.self)
        let trimmed = { (value: String?) -> String? in
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        let secret = trimmed(form.googleClientSecret)
        let sealed = try secret.map { try req.application.identity.seal($0) }
        try await req.settings.update { settings in
            var signIn = settings.signIn ?? ServerSettings.SignInSettings()
            signIn.appleInApps = form.appleInApps == "on"
            signIn.appleServicesID = trimmed(form.appleServicesID)
            signIn.googleClientID = trimmed(form.googleClientID)
            if let sealed { signIn.sealedGoogleClientSecret = sealed }
            if form.removeGoogleSecret == "on" || signIn.googleClientID == nil { signIn.sealedGoogleClientSecret = nil }
            settings.signIn = signIn
        }
        await req.accounts.audit(user: context.user, action: "sign_in_settings_changed", detail: "", ip: req.clientIP)
        return req.redirect(to: "/server/sign-in?saved=1")
    }
}
