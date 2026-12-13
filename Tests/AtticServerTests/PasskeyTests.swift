@testable import AtticServer
import AtticAPI
import Crypto
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

/// Passkeys end to end, with the test playing the browser and authenticator: a real P-256
/// key, signed client data and authenticator data, over the https address.
@Suite struct PasskeyTests {
    static let host = "attic.example.com"
    static let origin = "https://attic.example.com"

    /// A stand-in for a password manager holding one passkey.
    struct Authenticator {
        let key = P256.Signing.PrivateKey()
        let credentialID = [UInt8]((0..<16).map { _ in UInt8.random(in: 0 ... 255) })
        var counter: UInt32 = 0

        var rpIDHash: [UInt8] { Array(SHA256.hash(data: Data(PasskeyTests.host.utf8))) }

        static func clientData(_ type: String, challenge: String, origin: String = PasskeyTests.origin) -> [UInt8] {
            Array(#"{"type":"\#(type)","challenge":"\#(challenge)","origin":"\#(origin)","crossOrigin":false}"#.utf8)
        }

        /// `navigator.credentials.create()`'s answer, attestation "none".
        func register(challenge: String) -> [String: Any] {
            let raw = self.key.publicKey.rawRepresentation
            // Built a piece at a time: one long `+` chain times out Linux's type checker.
            var coseKey: [UInt8] = [0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20]
            coseKey += raw.prefix(32)
            coseKey += [0x22, 0x58, 0x20]
            coseKey += raw.suffix(32)
            var authData: [UInt8] = self.rpIDHash
            authData += [0x45]
            authData += Self.bigEndian(self.counter)
            authData += [UInt8](repeating: 0, count: 16)
            authData += [0, UInt8(self.credentialID.count)]
            authData += self.credentialID
            authData += coseKey
            var attestation: [UInt8] = [0xA3]
            attestation += Self.text("fmt")
            attestation += Self.text("none")
            attestation += Self.text("attStmt")
            attestation += [0xA0]
            attestation += Self.text("authData")
            attestation += [0x59]
            attestation += Self.bigEndian16(authData.count)
            attestation += authData
            return [
                "id": Base64URL.encode(self.credentialID), "rawId": Base64URL.encode(self.credentialID), "type": "public-key",
                "response": [
                    "clientDataJSON": Base64URL.encode(Self.clientData("webauthn.create", challenge: challenge)),
                    "attestationObject": Base64URL.encode(attestation),
                ],
            ]
        }

        /// `navigator.credentials.get()`'s answer.
        mutating func assert(challenge: String, origin: String = PasskeyTests.origin) throws -> [String: Any] {
            self.counter += 1
            var authData: [UInt8] = self.rpIDHash
            authData += [0x05]
            authData += Self.bigEndian(self.counter)
            let clientData = Self.clientData("webauthn.get", challenge: challenge, origin: origin)
            let signature = try self.key.signature(for: Data(authData) + Data(SHA256.hash(data: Data(clientData))))
            return [
                "id": Base64URL.encode(self.credentialID), "rawId": Base64URL.encode(self.credentialID), "type": "public-key",
                "response": [
                    "clientDataJSON": Base64URL.encode(clientData),
                    "authenticatorData": Base64URL.encode(authData),
                    "signature": Base64URL.encode(Array(signature.derRepresentation)),
                ],
            ]
        }

        static func text(_ string: String) -> [UInt8] { [0x60 | UInt8(string.utf8.count)] + Array(string.utf8) }
        static func bigEndian(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
        static func bigEndian16(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    }

    var https: HTTPHeaders {
        var headers = HTTPHeaders()
        headers.add(name: .host, value: Self.host)
        headers.add(name: "X-Forwarded-Proto", value: "https")
        headers.add(name: "Sec-Fetch-Site", value: "same-origin")
        return headers
    }

    func headers(cookie: String?) -> HTTPHeaders {
        var headers = self.https
        if let cookie { headers.add(name: .cookie, value: "\(AuthenticateMiddleware.secureSessionCookie)=\(cookie)") }
        return headers
    }

    /// Posts JSON and returns the status, the decoded answer and the session cookie it set.
    func post(_ app: Application, _ path: String, _ body: [String: Any], cookie: String? = nil) async throws
        -> (HTTPStatus, [String: Any], String?)
    {
        var result: (HTTPStatus, [String: Any], String?) = (.ok, [:], nil)
        try await app.testing().test(.POST, path, headers: self.headers(cookie: cookie), beforeRequest: { req in
            req.headers.contentType = .json
            req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: body))
        }, afterResponse: { res in
            let json = (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:]
            result = (res.status, json, res.headers.setCookie?[AuthenticateMiddleware.secureSessionCookie]?.string)
        })
        return result
    }

    func challenge(_ answer: [String: Any]) throws -> (ticket: String, challenge: String) {
        let publicKey = try #require(answer["publicKey"] as? [String: Any])
        return (try #require(answer["ticket"] as? String), try #require(publicKey["challenge"] as? String))
    }

    /// Signs in with the password over https, before two-factor is on.
    func passwordSession(_ app: Application) async throws -> String {
        var cookie = ""
        try await app.testing().test(.POST, "login", headers: self.https, beforeRequest: { req in
            try req.content.encode(["username": "anthony", "password": "correct horse battery", "next": "/browse"], as: .urlEncodedForm)
        }, afterResponse: { res in
            cookie = res.headers.setCookie?[AuthenticateMiddleware.secureSessionCookie]?.string ?? ""
        })
        #expect(!cookie.isEmpty)
        return cookie
    }

    func addPasskey(_ app: Application, _ authenticator: Authenticator, cookie: String) async throws {
        let (status, options, _) = try await self.post(app, "account/passkeys/options", [:], cookie: cookie)
        #expect(status == .ok)
        let publicKey = try #require(options["publicKey"] as? [String: Any])
        #expect((publicKey["rp"] as? [String: Any])?["id"] as? String == Self.host)
        let (ticket, challenge) = try self.challenge(options)
        let (added, answer, _) = try await self.post(app, "account/passkeys",
                                                     ["ticket": ticket, "credential": authenticator.register(challenge: challenge)],
                                                     cookie: cookie)
        #expect(added == .ok, "\(answer)")
        #expect(answer["redirect"] as? String == "/account?passkey=added")
    }

    @Test func aPasskeySignsInWithoutTheAuthenticatorCode() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            var authenticator = Authenticator()
            try await self.addPasskey(app, authenticator, cookie: try await self.passwordSession(app))
            let stored = try #require(try await PasskeyRecord.query(on: app.db).first())
            #expect(stored.relyingPartyID == Self.host)

            // Two-factor on: the password alone now stops at the code page.
            let user = try #require(try await UserRecord.query(on: app.db).first())
            user.totpSecret = try app.identity.seal("JBSWY3DPEHPK3PXP")
            try await user.update(on: app.db)
            try await app.testing().test(.POST, "login", headers: self.https, beforeRequest: { req in
                try req.content.encode(["username": "anthony", "password": "correct horse battery"], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.headers.first(name: .location) == "/login/code")
            })

            // The passkey goes straight through.
            let (_, options, _) = try await self.post(app, "login/passkey/options", [:])
            let (ticket, challenge) = try self.challenge(options)
            let (status, answer, cookie) = try await self.post(app, "login/passkey", [
                "ticket": ticket, "credential": try authenticator.assert(challenge: challenge), "next": "/browse/abc",
            ])
            #expect(status == .ok, "\(answer)")
            #expect(answer["redirect"] as? String == "/browse/abc")
            let session = try #require(cookie)
            try await app.testing().test(.GET, "account", headers: self.headers(cookie: session)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("Passkeys"))
                #expect(res.body.string.contains(Self.host))
            }

            // The same ticket can't be used twice.
            let (replayed, _, _) = try await self.post(app, "login/passkey", [
                "ticket": ticket, "credential": try authenticator.assert(challenge: challenge),
            ])
            #expect(replayed == .unauthorized)
            let audit = try await AuditEventRecord.query(on: app.db).filter(\.$action == "sign_in_passkey").count()
            #expect(audit == 1)
        }
    }

    @Test func anAssertionForAnotherSiteIsRefused() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            var authenticator = Authenticator()
            try await self.addPasskey(app, authenticator, cookie: try await self.passwordSession(app))
            let (_, options, _) = try await self.post(app, "login/passkey/options", [:])
            let (ticket, challenge) = try self.challenge(options)
            let (status, answer, cookie) = try await self.post(app, "login/passkey", [
                "ticket": ticket, "credential": try authenticator.assert(challenge: challenge, origin: "https://evil.example"),
            ])
            #expect(status == .unauthorized)
            #expect(answer["reason"] as? String != nil)
            #expect(cookie == nil)
        }
    }

    @Test func theAppsTradeABrowserSheetPasskeyForTokens() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            var authenticator = Authenticator()
            try await self.addPasskey(app, authenticator, cookie: try await self.passwordSession(app))
            let user = try #require(try await UserRecord.query(on: app.db).first())
            user.totpSecret = try app.identity.seal("JBSWY3DPEHPK3PXP")
            try await user.update(on: app.db)

            let verifier = RandomToken.make() + RandomToken.make()
            let codeChallenge = SignInConfig.codeChallenge(for: verifier)
            try await app.testing().test(.GET, "login/passkey?intent=app&code_challenge=\(codeChallenge)", headers: self.https) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("data-code-challenge=\"\(codeChallenge)\""))
            }
            let (_, options, _) = try await self.post(app, "login/passkey/options", [:])
            let (ticket, challenge) = try self.challenge(options)
            let (status, answer, cookie) = try await self.post(app, "login/passkey", [
                "ticket": ticket, "credential": try authenticator.assert(challenge: challenge), "codeChallenge": codeChallenge,
            ])
            #expect(status == .ok)
            #expect(cookie == nil)
            let redirect = try #require((answer["redirect"] as? String).flatMap(URLComponents.init(string:)))
            #expect(redirect.scheme == "attic")
            let code = try #require(redirect.queryItems?.first { $0.name == "code" }?.value)

            try await app.testing().test(.POST, "api/v1/auth/exchange", beforeRequest: { req in
                try req.content.encode(ExchangeCodeRequest(code: code, codeVerifier: verifier, deviceName: "iPhone", platform: .iOS))
            }, afterResponse: { res in
                #expect(res.status == .ok, "\(res.body.string)")
                let tokens = try res.content.decode(TokenResponse.self)
                #expect(tokens.user.username == "anthony")
            })
        }
    }

    @Test func passkeysNeedASecureNamedAddress() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            try await app.testing().test(.POST, "login/passkey/options", headers: ["Host": "192.168.1.20:8080"]) { res in
                #expect(res.status == .badRequest)
            }
            try await app.testing().test(.POST, "login/passkey/options", headers: ["Host": "attic.example.com"]) { res in
                #expect(res.status == .badRequest)
            }
            #expect(PasskeyRelyingParty.isIPAddress("10.0.0.1"))
            #expect(PasskeyRelyingParty.isIPAddress("fe80::1"))
            #expect(!PasskeyRelyingParty.isIPAddress("intersect.local"))
        }
    }

    @Test func removingAPasskeyStopsItWorking() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            var authenticator = Authenticator()
            let session = try await self.passwordSession(app)
            try await self.addPasskey(app, authenticator, cookie: session)
            let id = try #require(try await PasskeyRecord.query(on: app.db).first()?.requireID())
            try await app.testing().test(.POST, "account/passkeys/\(id)/remove", headers: self.headers(cookie: session)) { res in
                #expect(res.headers.first(name: .location) == "/account?passkey=removed")
            }
            let (_, options, _) = try await self.post(app, "login/passkey/options", [:])
            let (ticket, challenge) = try self.challenge(options)
            let (status, _, _) = try await self.post(app, "login/passkey", [
                "ticket": ticket, "credential": try authenticator.assert(challenge: challenge),
            ])
            #expect(status == .unauthorized)
        }
    }
}
