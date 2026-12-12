import AtticAPI
import Crypto
import Fluent
import Vapor

/// OAuth 2.1 for MCP clients: metadata discovery, dynamic registration, a consent screen
/// signed in with Attic, and PKCE-only authorization codes. Tokens are ordinary Attic
/// device tokens, so each connected assistant shows in Account › Devices and can be
/// signed out there.
struct OAuthController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get(".well-known", "oauth-protected-resource", use: self.protectedResource)
        routes.get(".well-known", "oauth-protected-resource", "mcp", use: self.protectedResource)
        routes.get(".well-known", "oauth-authorization-server", use: self.authorizationServer)
        let oauth = routes.grouped("oauth")
        oauth.post("register", use: self.register)
        oauth.get("authorize", use: self.authorizePage)
        oauth.post("authorize", use: self.authorize)
        oauth.post("token", use: self.token)
    }

    /// The address clients reach this server at, from the request itself.
    static func issuer(for req: Request) -> String {
        let scheme = req.headers.first(name: "X-Forwarded-Proto") ?? (req.application.attic.isDevelopment ? "http" : "https")
        let host = req.headers.first(name: "X-Forwarded-Host") ?? req.headers.first(name: .host) ?? "attic.local"
        return "\(scheme)://\(host)"
    }

    static let scopesOffered: [Scope] = [.read, .write, .share, .admin]

    // MARK: Metadata

    struct ProtectedResource: Content {
        var resource: String
        var authorization_servers: [String]
        var scopes_supported: [String]
        var bearer_methods_supported = ["header"]
    }

    @Sendable
    func protectedResource(req: Request) async throws -> ProtectedResource {
        let base = Self.issuer(for: req)
        return ProtectedResource(resource: "\(base)/mcp", authorization_servers: [base], scopes_supported: Self.scopesOffered.map(\.rawValue))
    }

    struct AuthorizationServer: Content {
        var issuer: String
        var authorization_endpoint: String
        var token_endpoint: String
        var registration_endpoint: String
        var response_types_supported = ["code"]
        var grant_types_supported = ["authorization_code", "refresh_token"]
        var code_challenge_methods_supported = ["S256"]
        var token_endpoint_auth_methods_supported = ["none"]
        var scopes_supported: [String]
    }

    @Sendable
    func authorizationServer(req: Request) async throws -> AuthorizationServer {
        let base = Self.issuer(for: req)
        return AuthorizationServer(
            issuer: base,
            authorization_endpoint: "\(base)/oauth/authorize",
            token_endpoint: "\(base)/oauth/token",
            registration_endpoint: "\(base)/oauth/register",
            scopes_supported: Self.scopesOffered.map(\.rawValue),
        )
    }

    // MARK: Registration

    struct RegistrationRequest: Content {
        var client_name: String?
        var redirect_uris: [String]
    }

    struct RegistrationResponse: Content {
        var client_id: String
        var client_name: String
        var redirect_uris: [String]
        var token_endpoint_auth_method = "none"
        var grant_types = ["authorization_code", "refresh_token"]
        var response_types = ["code"]
    }

    struct OAuthError: Error, AsyncResponseEncodable {
        var error: String
        var description: String
        var status: HTTPStatus = .badRequest

        func encodeResponse(for _: Request) async throws -> Response {
            let response = Response(status: self.status)
            try response.content.encode(["error": self.error, "error_description": self.description], as: .json)
            return response
        }
    }

    /// HTTPS anywhere, plain HTTP only to this machine, or an app's own scheme.
    static func isAllowedRedirect(_ uri: String) -> Bool {
        guard let url = URL(string: uri), let scheme = url.scheme?.lowercased(), url.fragment == nil else { return false }
        switch scheme {
        case "https": return url.host() != nil
        case "http": return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host() ?? "")
        case "javascript", "data", "file", "vbscript": return false
        default: return true
        }
    }

    @Sendable
    func register(req: Request) async throws -> Response {
        guard try await req.settings.current().mcpEnabled else {
            return try await OAuthError(error: "access_denied", description: "MCP is turned off on this server.", status: .forbidden).encodeResponse(for: req)
        }
        let body = try req.content.decode(RegistrationRequest.self)
        guard !body.redirect_uris.isEmpty, body.redirect_uris.count <= 10, body.redirect_uris.allSatisfy(Self.isAllowedRedirect) else {
            return try await OAuthError(error: "invalid_redirect_uri", description: "Redirect URIs must be HTTPS, localhost or an app scheme.").encodeResponse(for: req)
        }
        let name = String((body.client_name ?? "MCP client").prefix(80))
        let client = OAuthClientRecord(clientID: "mcp_" + RandomToken.make().prefix(24), name: name, redirectURIs: body.redirect_uris)
        try await client.create(on: req.db)
        let response = Response(status: .created)
        try response.content.encode(RegistrationResponse(client_id: client.clientID, client_name: name, redirect_uris: body.redirect_uris), as: .json)
        return response
    }

    // MARK: Consent

    struct AuthorizeQuery: Content {
        var response_type: String
        var client_id: String
        var redirect_uri: String
        var code_challenge: String
        var code_challenge_method: String
        var state: String?
        var scope: String?
    }

    struct ScopeChoice: Encodable {
        var name: String
        var title: String
        var detail: String
        var checked: Bool
    }

    struct ConsentContext: Encodable {
        var title = "Connect an assistant – Attic"
        var serverName: String
        var clientName: String
        var redirectHost: String
        var username: String
        var scopes: [ScopeChoice]
        var query: [Field]
        var proof: String
    }

    func validate(_ query: AuthorizeQuery, req: Request) async throws -> OAuthClientRecord {
        guard try await req.settings.current().mcpEnabled else { throw Abort(.forbidden, reason: "MCP is turned off on this server.") }
        guard let client = try await OAuthClientRecord.query(on: req.db).filter(\.$clientID == query.client_id).first() else {
            throw Abort(.badRequest, reason: "This app isn't registered with Attic.")
        }
        // Never redirect anywhere the client didn't register: errors stay on Attic's page.
        guard client.redirectURIList.contains(query.redirect_uri) else {
            throw Abort(.badRequest, reason: "The redirect address doesn't match the app's registration.")
        }
        guard query.response_type == "code", query.code_challenge_method == "S256", query.code_challenge.count >= 43 else {
            throw Abort(.badRequest, reason: "Only authorization codes with PKCE (S256) are supported.")
        }
        return client
    }

    /// Binds a consent form to the signed-in session and the request, so another site
    /// can't post one.
    static func consentProof(_ query: AuthorizeQuery, deviceID: UUID, key: Data) -> String {
        let message = [deviceID.uuidString, query.client_id, query.redirect_uri, query.code_challenge, query.state ?? ""].joined(separator: "\n")
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key))
        return Data(mac).base64EncodedString()
    }

    @Sendable
    func authorizePage(req: Request) async throws -> View {
        let query = try req.query.decode(AuthorizeQuery.self)
        let client = try await self.validate(query, req: req)
        guard let context = req.authContext else {
            let next = req.url.string.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "/"
            throw Abort.redirect(to: "/login?next=\(next)")
        }
        let settings = try await req.settings.current()
        let requested = query.scope.map(Scope.parse) ?? [.read]
        let adminAllowed = settings.mcpAdminScopeAllowed && context.user.role.isAdmin
        var choices = [
            ScopeChoice(name: "read", title: "Read your files", detail: "List, search and open files in your Attic.", checked: true),
            ScopeChoice(name: "write", title: "Change your files", detail: "Create, edit, move and delete. Deleted files go to the trash.",
                        checked: requested.contains(.write)),
            ScopeChoice(name: "share", title: "Share links", detail: "Create links to your files.", checked: requested.contains(.share)),
        ]
        if adminAllowed {
            choices.append(ScopeChoice(name: "admin", title: "Run the server", detail: "See people, storage and health.", checked: false))
        }
        var fields = [
            "response_type": query.response_type, "client_id": query.client_id, "redirect_uri": query.redirect_uri,
            "code_challenge": query.code_challenge, "code_challenge_method": query.code_challenge_method,
        ]
        if let state = query.state { fields["state"] = state }
        return try await req.view.render("oauth-consent", ConsentContext(
            serverName: settings.name,
            clientName: client.name,
            redirectHost: URL(string: query.redirect_uri)?.host() ?? query.redirect_uri,
            username: context.user.username,
            scopes: choices,
            query: fields.sorted { $0.key < $1.key }.map { Field(name: $0.key, value: $0.value) },
            proof: Self.consentProof(query, deviceID: context.deviceID, key: req.application.identity.signingKeyData),
        ))
    }

    struct Field: Encodable {
        var name: String
        var value: String
    }

    struct ConsentForm: Content {
        var decision: String
        var proof: String
        var scopes: [String]?
    }

    @Sendable
    func authorize(req: Request) async throws -> Response {
        let query = try req.content.decode(AuthorizeQuery.self)
        let form = try req.content.decode(ConsentForm.self)
        let client = try await self.validate(query, req: req)
        guard let context = req.authContext else { throw Abort(.unauthorized) }
        let expected = Self.consentProof(query, deviceID: context.deviceID, key: req.application.identity.signingKeyData)
        guard form.proof == expected else { throw Abort(.forbidden, reason: "This consent form has expired. Try connecting again.") }

        var redirect = URLComponents(string: query.redirect_uri)!
        var items = redirect.queryItems ?? []
        if let state = query.state { items.append(URLQueryItem(name: "state", value: state)) }
        guard form.decision == "allow" else {
            items.append(URLQueryItem(name: "error", value: "access_denied"))
            redirect.queryItems = items
            return req.redirect(to: redirect.string!)
        }
        let settings = try await req.settings.current()
        var scopes = Set((form.scopes ?? []).compactMap(Scope.init(rawValue:))).intersection(Self.scopesOffered)
        scopes.insert(.read)
        if scopes.contains(.admin), !(settings.mcpAdminScopeAllowed && context.user.role.isAdmin) { scopes.remove(.admin) }

        let code = RandomToken.make()
        let record = OAuthCodeRecord()
        record.codeHash = RandomToken.hash(code)
        record.clientID = client.clientID
        record.userID = context.userID
        record.redirectURI = query.redirect_uri
        record.codeChallenge = query.code_challenge
        record.scopes = Scope.format(scopes)
        record.expiresAt = Date().addingTimeInterval(600)
        try await record.create(on: req.db)
        await req.accounts.audit(user: context.user, action: "mcp_authorized", detail: "\(client.name): \(record.scopes)", ip: req.clientIP)

        items.append(URLQueryItem(name: "code", value: code))
        redirect.queryItems = items
        return req.redirect(to: redirect.string!)
    }

    // MARK: Tokens

    struct TokenForm: Content {
        var grant_type: String
        var code: String?
        var redirect_uri: String?
        var client_id: String?
        var code_verifier: String?
        var refresh_token: String?
    }

    struct TokenReply: Content {
        var access_token: String
        var token_type = "Bearer"
        var expires_in: Int
        var refresh_token: String
        var scope: String
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    @Sendable
    func token(req: Request) async throws -> Response {
        let form = try req.content.decode(TokenForm.self)
        let reply: TokenReply
        do {
            switch form.grant_type {
            case "authorization_code": reply = try await self.exchangeCode(form, req: req)
            case "refresh_token": reply = try await self.refresh(form, req: req)
            default: throw OAuthError(error: "unsupported_grant_type", description: "Use authorization_code or refresh_token.")
            }
        } catch let error as OAuthError {
            return try await error.encodeResponse(for: req)
        }
        let response = Response(status: .ok)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        try response.content.encode(reply, as: .json)
        return response
    }

    private func exchangeCode(_ form: TokenForm, req: Request) async throws -> TokenReply {
        guard let code = form.code, let verifier = form.code_verifier, let clientID = form.client_id,
              let record = try await OAuthCodeRecord.query(on: req.db).filter(\.$codeHash == RandomToken.hash(code)).first()
        else { throw OAuthError(error: "invalid_grant", description: "The code is unknown or was already used.") }
        // Single use, whatever happens next.
        try await record.delete(on: req.db)
        guard record.expiresAt > Date(), record.clientID == clientID, record.redirectURI == form.redirect_uri,
              RandomToken.constantTimeEquals(Self.challenge(for: verifier), record.codeChallenge)
        else { throw OAuthError(error: "invalid_grant", description: "The code doesn't match this request.") }
        guard let user = try await UserRecord.find(record.userID, on: req.db), user.status == .active,
              let client = try await OAuthClientRecord.query(on: req.db).filter(\.$clientID == clientID).first()
        else { throw OAuthError(error: "invalid_grant", description: "The account is unavailable.") }
        let scopes = Scope.parse(record.scopes)
        let tokens = try await req.accounts.issueTokens(for: user, deviceName: client.name, platform: .mcp, scopes: scopes, clientID: clientID)
        return TokenReply(access_token: tokens.accessToken, expires_in: tokens.expiresIn, refresh_token: tokens.refreshToken, scope: record.scopes)
    }

    private func refresh(_ form: TokenForm, req: Request) async throws -> TokenReply {
        guard let token = form.refresh_token else { throw OAuthError(error: "invalid_request", description: "refresh_token is missing.") }
        do {
            let tokens = try await req.accounts.refresh(token)
            let device = try await DeviceRecord.find(tokens.deviceID, on: req.db)
            guard device?.platform == .mcp, device?.clientID == form.client_id || form.client_id == nil else {
                throw OAuthError(error: "invalid_grant", description: "This token belongs to another client.")
            }
            return TokenReply(access_token: tokens.accessToken, expires_in: tokens.expiresIn, refresh_token: tokens.refreshToken,
                              scope: device?.scopes ?? "read")
        } catch is AtticError {
            throw OAuthError(error: "invalid_grant", description: "The refresh token is no longer valid.")
        }
    }
}
