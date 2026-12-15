import AtticAPI
@testable import AtticServer
import Crypto
import Foundation
import Testing
import VaporTesting

struct MCPTests {
    struct TokenRequest: Content {
        var grant_type = "authorization_code"
        var code: String
        var redirect_uri: String
        var client_id: String
        var code_verifier: String
    }

    static let redirect = "http://localhost:4567/callback"
    static let verifier = String(repeating: "v", count: 50)

    /// Registers a client, consents as the owner with `scopes`, and returns an access token.
    func connect(_ app: Application, scopes: [String]) async throws -> String {
        var clientID = ""
        try await app.testing().test(.POST, "oauth/register", beforeRequest: { req in
            try req.content.encode(OAuthController.RegistrationRequest(client_name: "Test Assistant", redirect_uris: [Self.redirect]))
        }, afterResponse: { res in
            #expect(res.status == .created)
            clientID = try res.content.decode(OAuthController.RegistrationResponse.self).client_id
        })
        let cookie = try await WebTests().signIn(app)
        let challenge = OAuthController.challenge(for: Self.verifier)
        var headers = HTTPHeaders()
        headers.add(name: .cookie, value: "\(AuthenticateMiddleware.sessionCookie)=\(cookie)")
        let query = "response_type=code&client_id=\(clientID)&redirect_uri=\(Self.redirect.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&code_challenge=\(challenge)&code_challenge_method=S256&state=xyz&scope=read%20write"
        // The authorization endpoint hands the request to the web app's consent page.
        try await app.testing().test(.GET, "oauth/authorize?\(query)", headers: headers) { res in
            #expect(res.status == .seeOther)
            #expect(res.headers.first(name: .location) == "/oauth/consent?\(query)")
        }
        try await app.testing().test(.GET, "oauth/consent?\(query)", headers: headers) { res in
            #expect(res.status == .ok)
            #expect(res.body.string.contains("<div id=\"root\">"))
        }
        // Signed out, the page's data isn't there.
        #expect(try await WebJSON.get(app, "api/v1/web/oauth/consent?\(query)").status == .unauthorized)
        let consent = try await WebJSON.get(app, "api/v1/web/oauth/consent?\(query)", headers: headers)
        #expect(consent.status == .ok)
        #expect(consent["clientName"] as? String == "Test Assistant")
        #expect(consent["redirectHost"] as? String == "localhost")
        let offered = (consent["scopes"] as? [[String: Any]]) ?? []
        #expect(offered.first { $0["name"] as? String == "write" }?["checked"] as? Bool == true)
        let proof = consent["proof"] as? String ?? ""
        #expect(!proof.isEmpty)

        func decide(_ decision: String, proof: String) async throws -> WebJSON.Answer {
            try await WebJSON.send(app, .POST, "api/v1/web/oauth/consent", headers: headers, body: [
                "response_type": "code", "client_id": clientID, "redirect_uri": Self.redirect, "code_challenge": challenge,
                "code_challenge_method": "S256", "state": "xyz", "decision": decision, "proof": proof, "scopes": scopes,
            ])
        }
        // A forged or stale proof is refused; refusing sends the browser back with an error.
        #expect(try await decide("allow", proof: "forged").status == .forbidden)
        let denied = URLComponents(string: try await decide("deny", proof: proof)["redirect"] as? String ?? "")
        #expect(denied?.queryItems?.first { $0.name == "error" }?.value == "access_denied")
        #expect(denied?.queryItems?.first { $0.name == "state" }?.value == "xyz")

        let allowed = try await decide("allow", proof: proof)
        #expect(allowed.status == .ok)
        let location = URLComponents(string: allowed["redirect"] as? String ?? "")
        #expect(location?.host == "localhost")
        #expect(location?.queryItems?.first { $0.name == "state" }?.value == "xyz")
        let code = location?.queryItems?.first { $0.name == "code" }?.value ?? ""
        #expect(!code.isEmpty)
        var token = ""
        try await app.testing().test(.POST, "oauth/token", beforeRequest: { req in
            try req.content.encode(TokenRequest(code: code, redirect_uri: Self.redirect, client_id: clientID, code_verifier: Self.verifier), as: .urlEncodedForm)
        }, afterResponse: { res in
            #expect(res.status == .ok)
            token = try res.content.decode(OAuthController.TokenReply.self).access_token
        })
        // A code works once.
        try await app.testing().test(.POST, "oauth/token", beforeRequest: { req in
            try req.content.encode(TokenRequest(code: code, redirect_uri: Self.redirect, client_id: clientID, code_verifier: Self.verifier), as: .urlEncodedForm)
        }, afterResponse: { res in
            #expect(res.status == .badRequest)
        })
        return token
    }

    func rpc(_ app: Application, token: String, _ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
        var reply: JSONValue = .null
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: token)
        try await app.testing().test(.POST, "mcp", headers: headers, beforeRequest: { req in
            try req.content.encode(["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params] as JSONValue, as: .json)
        }, afterResponse: { res in
            #expect(res.status == .ok)
            reply = try res.content.decode(JSONValue.self)
        })
        return reply
    }

    func text(_ reply: JSONValue) -> String {
        if case let .array(content)? = reply["result"]?["content"] { return content.first?["text"]?.string ?? "" }
        return ""
    }

    @Test func discoveryPointsAtTheAuthorizationServer() async throws {
        try await withTestApp { app in
            try await app.testing().test(.POST, "mcp") { res in
                #expect(res.status == .unauthorized)
                #expect(res.headers.first(name: .wwwAuthenticate)?.contains("oauth-protected-resource") == true)
            }
            try await app.testing().test(.GET, ".well-known/oauth-authorization-server") { res in
                let metadata = try res.content.decode(OAuthController.AuthorizationServer.self)
                #expect(metadata.code_challenge_methods_supported == ["S256"])
                #expect(metadata.token_endpoint.hasSuffix("/oauth/token"))
            }
        }
    }

    @Test func redirectsMustBeSafe() {
        #expect(OAuthController.isAllowedRedirect("https://claude.ai/api/mcp/auth_callback"))
        #expect(OAuthController.isAllowedRedirect("http://127.0.0.1:3000/cb"))
        #expect(OAuthController.isAllowedRedirect("cursor://callback"))
        #expect(!OAuthController.isAllowedRedirect("http://evil.example/cb"))
        #expect(!OAuthController.isAllowedRedirect("javascript:alert(1)"))
    }

    @Test func aReadOnlyAssistantCanListButNotWrite() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            _ = try await client.upload(Data("milk, eggs".utf8), name: "groceries.txt", in: docs.id)
            let token = try await self.connect(app, scopes: ["read"])

            let initialize = try await self.rpc(app, token: token, "initialize", ["protocolVersion": "2025-06-18"])
            #expect(initialize["result"]?["serverInfo"]?["name"]?.string == "attic")

            let list = try await self.rpc(app, token: token, "tools/list")
            guard case let .array(tools)? = list["result"]?["tools"] else { Issue.record("no tools"); return }
            let names = tools.compactMap { $0["name"]?.string }
            #expect(names.contains("read_file"))
            #expect(!names.contains("write_file"))

            let listing = try await self.rpc(app, token: token, "tools/call", ["name": "list_folder", "arguments": ["path": "/Documents"]])
            #expect(self.text(listing).contains("/Documents/groceries.txt"))
            let read = try await self.rpc(app, token: token, "tools/call", ["name": "read_file", "arguments": ["path": "/Documents/groceries.txt"]])
            #expect(self.text(read) == "milk, eggs")
            let write = try await self.rpc(app, token: token, "tools/call", ["name": "write_file", "arguments": ["path": "/x.txt", "content": "hi"]])
            #expect(write["result"]?["isError"] == .bool(true))
        }
    }

    @Test func aWritingAssistantCanCreateMoveAndTrash() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let token = try await self.connect(app, scopes: ["read", "write"])
            _ = try await self.rpc(app, token: token, "tools/call", ["name": "create_folder", "arguments": ["path": "/Notes"]])
            let write = try await self.rpc(app, token: token, "tools/call", ["name": "write_file", "arguments": ["path": "/Notes/plan.md", "content": "# Plan"]])
            #expect(self.text(write).contains("Created /Notes/plan.md"))
            let update = try await self.rpc(app, token: token, "tools/call", ["name": "write_file", "arguments": ["path": "/Notes/plan.md", "content": "# Plan v2"]])
            #expect(self.text(update).contains("Updated"))
            let info = try await self.rpc(app, token: token, "tools/call", ["name": "file_info", "arguments": ["path": "/Notes/plan.md"]])
            #expect(self.text(info).contains("Earlier versions: 1"))
            let move = try await self.rpc(app, token: token, "tools/call", ["name": "move", "arguments": ["from": "/Notes/plan.md", "to": "/plan.md"]])
            #expect(self.text(move) == "Moved to /plan.md.")
            let escape = try await self.rpc(app, token: token, "tools/call", ["name": "read_file", "arguments": ["path": "/../etc/passwd"]])
            #expect(escape["result"]?["isError"] == .bool(true))
            let delete = try await self.rpc(app, token: token, "tools/call", ["name": "delete", "arguments": ["path": "/plan.md"]])
            #expect(self.text(delete).contains("trash"))
        }
    }

    @Test func theWebSessionCookieCantCallMCP() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await WebTests().signIn(app)
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(AuthenticateMiddleware.sessionCookie)=\(cookie)")
            headers.add(name: "X-Attic-Web", value: "1")
            try await app.testing().test(.POST, "mcp", headers: headers, beforeRequest: { req in
                try req.content.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/list"] as JSONValue, as: .json)
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
            })
        }
    }
}
