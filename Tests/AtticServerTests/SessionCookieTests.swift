@testable import AtticServer
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite struct SessionCookieTests {
    let web = WebTests()

    func signIn(_ app: Application, headers: HTTPHeaders = [:], remember: Bool = true) async throws -> HTTPCookies.Value? {
        try await WebSession.signIn(app, remember: remember, headers: headers).session
    }

    /// Cookies are shared by every port of a host, and a browser won't let a plain-HTTP page
    /// replace a Secure cookie. Using the HTTPS address once must not lock out the HTTP one.
    @Test func httpAndHTTPSSessionsUseTheirOwnCookies() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let plain = try #require(try await self.signIn(app))
            #expect(!plain.isSecure)
            var https = HTTPHeaders()
            https.add(name: "X-Forwarded-Proto", value: "https")
            let secure = try #require(try await self.signIn(app, headers: https))
            #expect(secure.isSecure)
            #expect(AuthenticateMiddleware.secureSessionCookie.hasPrefix("__Secure-"))
            #expect(AuthenticateMiddleware.sessionCookie != AuthenticateMiddleware.legacySessionCookie)
            // Each works on its own scheme, and the HTTPS one isn't read over HTTP.
            var onHTTPS = https
            onHTTPS.add(name: .cookie, value: "\(AuthenticateMiddleware.secureSessionCookie)=\(secure.string)")
            try await app.testing().test(.GET, "api/v1/me", headers: onHTTPS) { res in #expect(res.status == .ok) }
            var both = HTTPHeaders()
            both.add(name: .cookie, value: "\(AuthenticateMiddleware.legacySessionCookie)=stale; \(AuthenticateMiddleware.sessionCookie)=\(plain.string)")
            try await app.testing().test(.GET, "api/v1/me", headers: both) { res in #expect(res.status == .ok) }
        }
    }

    @Test func plainHTTPKeepsTheCookieUsable() async throws {
        try await withTestApp { app in
            #expect(!app.attic.isDevelopment)
            _ = try await TestClient.owner(app)
            let cookie = try #require(try await self.signIn(app))
            // A Secure cookie over http://<address>:8080 is dropped, and every page asks again.
            #expect(!cookie.isSecure)
            #expect(cookie.maxAge == Int(WebController.sessionLifetime))
        }
    }

    @Test func httpsThroughAProxyMarksItSecure() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try #require(try await self.signIn(app, headers: ["X-Forwarded-Proto": "https"]))
            #expect(cookie.isSecure)
        }
    }

    @Test func eachPageVisitRenewsTheSession() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await self.web.signIn(app)
            for path in ["", "login", "starred", "server/people"] {
                try await app.testing().test(.GET, path, headers: self.web.cookieHeaders(cookie)) { res in
                    #expect(res.status == .ok, "\(path)")
                    let renewed = res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]
                    #expect(renewed?.string == cookie, "\(path)")
                    #expect(renewed?.maxAge == Int(WebController.sessionLifetime))
                }
            }
            // Signing out still clears it.
            try await app.testing().test(.POST, "api/v1/web/logout", headers: self.web.cookieHeaders(cookie, web: true)) { res in
                #expect(res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]?.string == "")
            }
        }
    }

    @Test func withoutRememberMeTheCookieEndsWithTheBrowser() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try #require(try await self.signIn(app, remember: false))
            #expect(cookie.maxAge == nil)
            #expect(cookie.expires == nil)
            // It still signs pages in, and a visit doesn't turn it into a lasting one.
            try await app.testing().test(.GET, "starred", headers: self.web.cookieHeaders(cookie.string)) { res in
                #expect(res.status == .ok)
                #expect(res.headers.setCookie?[AuthenticateMiddleware.sessionCookie] == nil)
            }
        }
    }

    @Test func twoFactorCodeHasItsOwnStep() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let secret = TOTP.makeSecret()
            let owner = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "anthony").first())
            owner.totpSecret = try app.identity.seal(secret)
            try await owner.update(on: app.db)

            let password = try await WebSession.signIn(app, next: "/links", remember: false)
            #expect(password.answer == "needsCode")
            #expect(password.session == nil)
            let pending = try #require(password.pending?.string)
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(WebController.pendingCookie)=\(pending)")
            headers.add(name: "X-Attic-Web", value: "1")

            func status() async throws -> [String: Any] {
                var answer: [String: Any] = [:]
                try await app.testing().test(.GET, "api/v1/web/login/code", headers: headers) { res in
                    answer = (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:]
                }
                return answer
            }
            func submit(_ code: String) async throws -> (HTTPStatus, [String: Any], HTTPCookies.Value?) {
                var result: (HTTPStatus, [String: Any], HTTPCookies.Value?) = (.ok, [:], nil)
                try await app.testing().test(.POST, "api/v1/web/login/code", headers: headers, beforeRequest: { req in
                    try req.content.encode(["code": code], as: .json)
                }, afterResponse: { res in
                    let json = (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:]
                    result = (res.status, json, res.headers.setCookie?[AuthenticateMiddleware.sessionCookie])
                })
                return result
            }

            #expect(try await status()["status"] as? String == "pending")
            #expect(try await submit("000000").0 == .unauthorized)
            let (finished, answer, session) = try await submit(TOTP.code(secret: secret) ?? "")
            #expect(finished == .ok)
            #expect(answer["next"] as? String == "/links")
            // Remember me was left off.
            #expect(session?.string.hasPrefix(WebController.sessionOnlyPrefix) == true)
            #expect(session?.maxAge == nil)
            let sessionValue = try #require(session?.string)
            // The new session works.
            var signedIn = HTTPHeaders()
            signedIn.add(name: .cookie, value: "\(AuthenticateMiddleware.sessionCookie)=\(sessionValue)")
            try await app.testing().test(.GET, "api/v1/me", headers: signedIn) { res in #expect(res.status == .ok) }
            // Safari can submit the code twice: the second gets the same session.
            let (again, againAnswer, againSession) = try await submit(TOTP.code(secret: secret) ?? "")
            #expect(again == .ok)
            #expect(againAnswer["next"] as? String == "/links")
            #expect(againSession?.string == sessionValue)
            let done = try await status()
            #expect(done["status"] as? String == "signedIn")
            #expect(done["next"] as? String == "/links")
        }
    }

    @Test func anExpiredCodeStepStartsOver() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(WebController.pendingCookie)=nothing")
            headers.add(name: "X-Attic-Web", value: "1")
            try await app.testing().test(.GET, "api/v1/web/login/code", headers: headers) { res in
                #expect(res.body.string.contains("expired"))
            }
            try await app.testing().test(.POST, "api/v1/web/login/code", headers: headers, beforeRequest: { req in
                try req.content.encode(["code": "123456"], as: .json)
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
                #expect(res.body.string.contains("expired"))
            })
        }
    }
}
