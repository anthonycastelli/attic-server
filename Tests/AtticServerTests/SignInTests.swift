import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

/// Google and Apple sign-in, with a fake in place of Apple's and Google's token checks.
struct SignInTests {
    /// Accepts tokens of the form "subject|nonce" and records the audiences it was asked for.
    static func fakeVerifier(appleEmail: String? = "alex@privaterelay.appleid.com") -> IdentityVerifier {
        IdentityVerifier(
            apple: { token, _, _ in
                let parts = token.split(separator: "|").map(String.init)
                guard parts.count == 2 else { throw AtticError(.notAuthenticated, "Bad token.") }
                return VerifiedIdentity(provider: .apple, subject: parts[0], email: appleEmail, nonce: parts[1])
            },
            google: { code, _, _, _, _, _ in
                let parts = code.split(separator: "|").map(String.init)
                return VerifiedIdentity(provider: .google, subject: parts[0], email: "alex@gmail.com", nonce: parts.count > 1 ? parts[1] : nil)
            },
        )
    }

    static func appleToken(_ subject: String, rawNonce: String) -> String {
        "\(subject)|\(SignInConfig.sha256Hex(rawNonce))"
    }

    @Test func appleInTheAppsNeedsAConnectedAccount() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            let owner = try await TestClient.owner(app)
            let request = AppleSignInRequest(identityToken: Self.appleToken("apple-123", rawNonce: "n1"), nonce: "n1",
                                             deviceName: "Alex's iPhone", platform: .iOS)
            try await app.testing().test(.POST, Endpoint.signInWithApple, beforeRequest: { req in
                try req.content.encode(request, using: AtticJSON.makeEncoder())
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
                #expect((try? res.content.decode(APIErrorBody.self))?.error == .identityNotLinked)
            })

            let linked: IdentityDTO = try await owner.send(.POST, Endpoint.linkApple,
                                                          body: LinkAppleRequest(identityToken: Self.appleToken("apple-123", rawNonce: "n2"), nonce: "n2"))
            #expect(linked.provider == .apple)

            try await app.testing().test(.POST, Endpoint.signInWithApple, beforeRequest: { req in
                try req.content.encode(request, using: AtticJSON.makeEncoder())
            }, afterResponse: { res in
                #expect(res.status == .ok, "\(res.body.string)")
                let tokens = try AtticJSON.makeDecoder().decode(TokenResponse.self, from: Data(res.body.readableBytesView))
                #expect(tokens.user.username == "anthony")
            })

            let identities: [IdentityDTO] = try await owner.send(.GET, Endpoint.myIdentities)
            #expect(identities.count == 1)
            #expect(identities.first?.lastUsedAt != nil)
        }
    }

    @Test func appleTokenWithTheWrongNonceIsRefused() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            let owner = try await TestClient.owner(app)
            let status = try await owner.status(.POST, Endpoint.linkApple,
                                                body: LinkAppleRequest(identityToken: Self.appleToken("apple-123", rawNonce: "one"), nonce: "two"))
            #expect(status == .unauthorized)
        }
    }

    @Test func oneAppleAccountBelongsToOnePerson() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            let owner = try await TestClient.owner(app)
            let member = try await TestClient.member(app, username: "riley")
            _ = try await owner.send(.POST, Endpoint.linkApple,
                                     body: LinkAppleRequest(identityToken: Self.appleToken("shared", rawNonce: "a"), nonce: "a"), as: IdentityDTO.self)
            let status = try await member.status(.POST, Endpoint.linkApple,
                                                 body: LinkAppleRequest(identityToken: Self.appleToken("shared", rawNonce: "b"), nonce: "b"))
            #expect(status == .conflict)
        }
    }

    @Test func twoFactorStillAppliesAfterApple() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            let owner = try await TestClient.owner(app)
            _ = try await owner.send(.POST, Endpoint.linkApple,
                                     body: LinkAppleRequest(identityToken: Self.appleToken("apple-2fa", rawNonce: "a"), nonce: "a"), as: IdentityDTO.self)
            let user = try #require(try await UserRecord.query(on: app.db).first())
            user.totpSecret = try app.identity.seal("JBSWY3DPEHPK3PXP")
            try await user.update(on: app.db)
            let request = AppleSignInRequest(identityToken: Self.appleToken("apple-2fa", rawNonce: "c"), nonce: "c",
                                             deviceName: "iPhone", platform: .iOS)
            try await app.testing().test(.POST, Endpoint.signInWithApple, beforeRequest: { req in
                try req.content.encode(request, using: AtticJSON.makeEncoder())
            }, afterResponse: { res in
                #expect((try? res.content.decode(APIErrorBody.self))?.error == .twoFactorRequired)
            })
        }
    }

    @Test func serverInfoOffersAppleUntilItsTurnedOff() async throws {
        try await withTestApp { app in
            var info = try await ServerInfoController.serverInfo(for: app)
            #expect(info.signInProviders == [.apple])
            try await app.settings.update { settings in
                var signIn = ServerSettings.SignInSettings()
                signIn.appleInApps = false
                settings.signIn = signIn
            }
            info = try await ServerInfoController.serverInfo(for: app)
            #expect(info.signInProviders == [])
        }
    }

    /// Google needs a public https address and a client; then an app's browser sign-in
    /// comes back with a code it trades for tokens using its PKCE verifier.
    @Test func googleBrowserSignInHandsTheAppACode() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            let owner = try await TestClient.owner(app)
            try await app.settings.update { settings in
                settings.remoteURL = "https://files.example.com"
                var signIn = ServerSettings.SignInSettings()
                signIn.googleClientID = "client.apps.googleusercontent.com"
                signIn.sealedGoogleClientSecret = try app.identity.seal("secret")
                settings.signIn = signIn
            }
            #expect(try await ServerInfoController.serverInfo(for: app).signInProviders == [.apple, .google])

            // Connect Google first (as the web Account page would, here straight through Accounts).
            let user = try #require(try await UserRecord.query(on: app.db).first())
            try await app.accounts.link(VerifiedIdentity(provider: .google, subject: "google-9", email: nil), to: user, ip: nil)
            _ = owner

            let verifier = String(repeating: "v", count: 64)
            let challenge = SignInConfig.codeChallenge(for: verifier)
            var headers = HTTPHeaders()
            headers.replaceOrAdd(name: .host, value: "files.example.com")
            var location = ""
            var binding = ""
            try await app.testing().test(.GET, "auth/google/start?intent=app&code_challenge=\(challenge)", headers: headers) { res in
                #expect(res.status == .seeOther, "\(res.status) \(res.headers) \(res.body.string.prefix(300))")
                location = res.headers.first(name: .location) ?? ""
                binding = res.headers.setCookie?[SignInWebController.bindingCookie]?.string ?? ""
            }
            #expect(location.hasPrefix("https://accounts.google.com/"))
            let query = try #require(URLComponents(string: location)?.queryItems)
            let state = try #require(query.first { $0.name == "state" }?.value)
            let nonce = try #require(query.first { $0.name == "nonce" }?.value)
            #expect(query.first { $0.name == "redirect_uri" }?.value == "https://files.example.com/auth/google/callback")

            headers.add(name: .cookie, value: "\(SignInWebController.bindingCookie)=\(binding)")
            let code = "google-9|\(nonce)".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            var callback = ""
            try await app.testing().test(.GET, "auth/google/callback?state=\(state)&code=\(code)", headers: headers) { res in
                callback = res.headers.first(name: .location) ?? ""
            }
            #expect(callback.hasPrefix("attic://auth?code="))
            let appCode = try #require(URLComponents(string: callback)?.queryItems?.first { $0.name == "code" }?.value)

            let wrong = ExchangeCodeRequest(code: appCode, codeVerifier: "not the verifier", deviceName: "Mac", platform: .macOS)
            try await app.testing().test(.POST, Endpoint.exchangeCode, beforeRequest: { req in
                try req.content.encode(wrong, using: AtticJSON.makeEncoder())
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
            })
            let right = ExchangeCodeRequest(code: appCode, codeVerifier: verifier, deviceName: "Mac", platform: .macOS)
            try await app.testing().test(.POST, Endpoint.exchangeCode, beforeRequest: { req in
                try req.content.encode(right, using: AtticJSON.makeEncoder())
            }, afterResponse: { res in
                #expect(res.status == .ok, "\(res.body.string)")
            })
            // Single use.
            try await app.testing().test(.POST, Endpoint.exchangeCode, beforeRequest: { req in
                try req.content.encode(right, using: AtticJSON.makeEncoder())
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
            })
        }
    }

    @Test func aCallbackFromAnotherBrowserIsRefused() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            _ = try await TestClient.owner(app)
            try await app.settings.update { settings in
                settings.remoteURL = "https://files.example.com"
                var signIn = ServerSettings.SignInSettings()
                signIn.googleClientID = "client"
                signIn.sealedGoogleClientSecret = try app.identity.seal("secret")
                settings.signIn = signIn
            }
            var headers = HTTPHeaders()
            headers.replaceOrAdd(name: .host, value: "files.example.com")
            var location = ""
            try await app.testing().test(.GET, "auth/google/start", headers: headers) { res in
                location = res.headers.first(name: .location) ?? ""
            }
            let state = try #require(URLComponents(string: location)?.queryItems?.first { $0.name == "state" }?.value)
            try await app.testing().test(.GET, "auth/google/callback?state=\(state)&code=x", headers: headers) { res in
                // Back to the sign-in screen, which shows the reason.
                #expect(res.status == .seeOther)
                let location = res.headers.first(name: .location) ?? ""
                #expect(location.hasPrefix("/login?"))
                #expect(location.removingPercentEncoding?.contains("different browser") == true)
            }
        }
    }

    @Test func theLastWayInCantBeRemovedWithoutAPassword() async throws {
        try await withTestApp { app in
            app.identityVerifier = Self.fakeVerifier()
            let owner = try await TestClient.owner(app)
            let identity: IdentityDTO = try await owner.send(.POST, Endpoint.linkApple,
                                                            body: LinkAppleRequest(identityToken: Self.appleToken("x", rawNonce: "a"), nonce: "a"))
            let user = try #require(try await UserRecord.query(on: app.db).first())
            user.passwordHash = nil
            try await user.update(on: app.db)
            #expect(try await owner.status(.DELETE, Endpoint.myIdentity(identity.id)) == .forbidden)
        }
    }
}
