import AtticAPI
import Fluent
import Vapor

/// The consent screen for MCP clients (`/oauth/consent` in the web app, where
/// `GET /oauth/authorize` sends the browser): what the client asks for, and the person's
/// answer, which comes back as the address to send the browser to with the code or the
/// refusal. The other OAuth endpoints stay in `OAuthController`.
struct OAuthConsentAPI {
    func boot(_ web: any RoutesBuilder) {
        web.get("oauth", "consent", use: self.consent)
        web.post("oauth", "consent", use: self.decide)
    }

    struct ScopeChoice: Encodable {
        var name: String
        var title: String
        var detail: String
        var checked: Bool
    }

    struct Consent: Encodable {
        var clientName: String
        /// Where the browser goes back to afterwards.
        var redirectHost: String
        var username: String
        var scopes: [ScopeChoice]
        /// Ties the answer to this session and this request; sent back with it.
        var proof: String
    }

    @Sendable
    func consent(req: Request) async throws -> Response {
        let context = try req.requireAuth(.full)
        let query = try req.query.decode(OAuthController.AuthorizeQuery.self)
        let client = try await OAuthController().validate(query, req: req)
        let settings = try await req.settings.current()
        let requested = query.scope.map(Scope.parse) ?? [.read]
        var choices = [
            ScopeChoice(name: "read", title: "Read your files", detail: "List, search and open files in your Attic.", checked: true),
            ScopeChoice(name: "write", title: "Change your files", detail: "Create, edit, move and delete. Deleted files go to the trash.",
                        checked: requested.contains(.write)),
            ScopeChoice(name: "share", title: "Share links", detail: "Create links to your files.", checked: requested.contains(.share)),
        ]
        if settings.mcpAdminScopeAllowed, context.user.role.isAdmin {
            choices.append(ScopeChoice(name: "admin", title: "Run the server", detail: "See people, storage and health.", checked: false))
        }
        return try WebAPI.json(Consent(
            clientName: client.name,
            redirectHost: URL(string: query.redirect_uri)?.host() ?? query.redirect_uri,
            username: context.user.username,
            scopes: choices,
            proof: OAuthController.consentProof(query, deviceID: context.deviceID, key: req.application.identity.signingKeyData),
        ))
    }

    struct Decision: Content {
        var response_type: String
        var client_id: String
        var redirect_uri: String
        var code_challenge: String
        var code_challenge_method: String
        var state: String?
        /// allow or deny.
        var decision: String
        var proof: String
        var scopes: [String]?

        var query: OAuthController.AuthorizeQuery {
            .init(response_type: self.response_type, client_id: self.client_id, redirect_uri: self.redirect_uri,
                  code_challenge: self.code_challenge, code_challenge_method: self.code_challenge_method, state: self.state)
        }
    }

    struct Redirect: Content {
        var redirect: String
    }

    @Sendable
    func decide(req: Request) async throws -> Redirect {
        let context = try req.requireAuth(.full)
        let body = try req.content.decode(Decision.self)
        let query = body.query
        let client = try await OAuthController().validate(query, req: req)
        let expected = OAuthController.consentProof(query, deviceID: context.deviceID, key: req.application.identity.signingKeyData)
        guard body.proof == expected else { throw Abort(.forbidden, reason: "This consent form has expired. Try connecting again.") }

        guard var redirect = URLComponents(string: query.redirect_uri) else { throw Abort(.badRequest) }
        var items = redirect.queryItems ?? []
        if let state = query.state { items.append(URLQueryItem(name: "state", value: state)) }
        guard body.decision == "allow" else {
            items.append(URLQueryItem(name: "error", value: "access_denied"))
            redirect.queryItems = items
            return Redirect(redirect: redirect.string ?? query.redirect_uri)
        }
        let settings = try await req.settings.current()
        var scopes = Set((body.scopes ?? []).compactMap(Scope.init(rawValue:))).intersection(OAuthController.scopesOffered)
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
        return Redirect(redirect: redirect.string ?? query.redirect_uri)
    }
}
