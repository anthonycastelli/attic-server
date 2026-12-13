import AtticAPI
import Fluent
import Vapor

/// Google and Apple sign-in for the apps, and the signed-in person's connected accounts.
struct IdentityController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let auth = routes.grouped("auth")
        auth.post("apple", use: self.signInWithApple)
        auth.post("exchange", use: self.exchange)

        let identities = routes.grouped("me", "identities")
        identities.get(use: self.list)
        identities.post("apple", use: self.linkApple)
        identities.post("google", "start", use: self.startGoogleLink)
        identities.delete(":identityID", use: self.unlink)
    }

    /// Checks an Apple identity token from the system sheet, including the nonce the app
    /// generated (the token carries its SHA-256).
    static func verifyAppleFromApp(_ token: String, nonce: String, req: Request) async throws -> VerifiedIdentity {
        let settings = try await req.settings.current()
        guard settings.signInAvailability.appleInApps else {
            throw AtticError(.forbidden, "Sign in with Apple is turned off on this server.")
        }
        let identity = try await req.application.identityVerifier.apple(token, SignInConfig.appleAppIDs(), req)
        guard !nonce.isEmpty, identity.nonce == SignInConfig.sha256Hex(nonce) else {
            throw AtticError(.notAuthenticated, "Apple didn't confirm that sign-in. Try again.")
        }
        return identity
    }

    @Sendable
    func signInWithApple(req: Request) async throws -> TokenResponse {
        let body = try req.content.decode(AppleSignInRequest.self)
        let limiter = req.application.signInLimiter
        try await limiter.check("ip:" + req.clientIP)
        let identity = try await Self.verifyAppleFromApp(body.identityToken, nonce: body.nonce, req: req)
        let (_, record) = try await req.accounts.linkedUser(identity)
        return try await req.accounts.signIn(identity: record, totpCode: body.totpCode,
                                             deviceName: body.deviceName, platform: body.platform, ip: req.clientIP)
    }

    /// Trades the code from `attic://auth?code=…` for tokens.
    @Sendable
    func exchange(req: Request) async throws -> TokenResponse {
        let body = try req.content.decode(ExchangeCodeRequest.self)
        let limiter = req.application.signInLimiter
        try await limiter.check("ip:" + req.clientIP)
        let expired = AtticError(.notAuthenticated, "That sign-in has expired. Try again.")
        guard let entry = await req.application.signInTickets.appCode(body.code, verifier: body.codeVerifier) else {
            await limiter.recordFailure("ip:" + req.clientIP)
            throw expired
        }
        let tokens: TokenResponse
        switch entry.subject {
        case let .identity(identityID):
            guard let record = try await IdentityRecord.query(on: req.db).filter(\.$id == identityID).with(\.$user).first()
            else { throw expired }
            tokens = try await req.accounts.signIn(identity: record, totpCode: body.totpCode,
                                                   deviceName: body.deviceName, platform: body.platform, ip: req.clientIP)
        case let .passkey(passkeyID):
            // The passkey was checked in the browser sheet; it needs no authenticator code.
            guard let record = try await PasskeyRecord.query(on: req.db).filter(\.$id == passkeyID).with(\.$user).first()
            else { throw expired }
            tokens = try await req.accounts.signIn(passkey: record, user: record.user, deviceName: body.deviceName,
                                                   platform: body.platform, ip: req.clientIP)
        }
        await req.application.signInTickets.consumeAppCode(body.code)
        return tokens
    }

    @Sendable
    func list(req: Request) async throws -> [IdentityDTO] {
        let context = try req.requireAuth()
        return try await req.accounts.identities(of: context.userID)
    }

    @Sendable
    func linkApple(req: Request) async throws -> IdentityDTO {
        let context = try req.requireAuth(.write)
        let body = try req.content.decode(LinkAppleRequest.self)
        let identity = try await Self.verifyAppleFromApp(body.identityToken, nonce: body.nonce, req: req)
        return try await req.accounts.link(identity, to: context.user, ip: req.clientIP).dto()
    }

    /// An address for the app to open in a browser sheet that connects a Google account.
    @Sendable
    func startGoogleLink(req: Request) async throws -> BrowserSignInStart {
        let context = try req.requireAuth(.write)
        let availability = try await req.settings.current().signInAvailability
        guard availability.google, let base = availability.baseURL else {
            throw AtticError(.forbidden, "Google sign-in isn't set up on this server.")
        }
        let ticket = await req.application.signInTickets.issueLinkStart(userID: context.userID)
        var url = base.appending(path: "auth/google/start")
        url.append(queryItems: [URLQueryItem(name: "ticket", value: ticket)])
        return BrowserSignInStart(url: url)
    }

    @Sendable
    func unlink(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.write)
        guard let id = req.parameters.get("identityID", as: UUID.self) else { throw AtticError.notFound("Sign-in method") }
        try await req.accounts.unlink(id, from: context.user, ip: req.clientIP)
        return .noContent
    }
}

