@testable import AtticServer
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite struct SessionCookieTests {
    let web = WebTests()

    func signIn(_ app: Application, headers: HTTPHeaders = [:], remember: Bool = true) async throws -> HTTPCookies.Value? {
        var cookie: HTTPCookies.Value?
        var form = ["username": "anthony", "password": "correct horse battery", "next": "/browse"]
        if remember { form["remember"] = "on" }
        try await app.testing().test(.POST, "login", headers: headers, beforeRequest: { req in
            try req.content.encode(form, as: .urlEncodedForm)
        }, afterResponse: { res in
            let secure = headers.first(name: "X-Forwarded-Proto") == "https"
            cookie = res.headers.setCookie?[secure ? AuthenticateMiddleware.secureSessionCookie : AuthenticateMiddleware.sessionCookie]
        })
        return cookie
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
            try await app.testing().test(.GET, "browse", headers: onHTTPS) { res in #expect(res.status == .ok) }
            var both = HTTPHeaders()
            both.add(name: .cookie, value: "\(AuthenticateMiddleware.legacySessionCookie)=stale; \(AuthenticateMiddleware.sessionCookie)=\(plain.string)")
            try await app.testing().test(.GET, "browse", headers: both) { res in #expect(res.status == .ok) }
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
            for path in ["browse", "account", "links", "trash"] {
                try await app.testing().test(.GET, path, headers: self.web.cookieHeaders(cookie)) { res in
                    #expect(res.status == .ok, "\(path)")
                    let renewed = res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]
                    #expect(renewed?.string == cookie, "\(path)")
                    #expect(renewed?.maxAge == Int(WebController.sessionLifetime))
                }
            }
            // Signing out still clears it.
            try await app.testing().test(.POST, "logout", headers: self.web.cookieHeaders(cookie)) { res in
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
            try await app.testing().test(.GET, "browse", headers: self.web.cookieHeaders(cookie.string)) { res in
                #expect(res.status == .ok)
                #expect(res.headers.setCookie?[AuthenticateMiddleware.sessionCookie] == nil)
            }
        }
    }

    @Test func signedInTheSignInPageMovesOn() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await self.web.signIn(app)
            // Back to the sign-in page after signing in goes where it was headed.
            try await app.testing().test(.GET, "login?next=/links", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.headers.first(name: .location) == "/links")
                #expect(res.headers.first(name: .cacheControl) == "no-store")
            }
            try await app.testing().test(.GET, "login") { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .cacheControl) == "no-store")
            }
        }
    }

    @Test func twoFactorCodeHasItsOwnPage() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let secret = TOTP.makeSecret()
            let owner = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "anthony").first())
            owner.totpSecret = try app.identity.seal(secret)
            try await owner.update(on: app.db)

            var pending = ""
            var sessionValue = ""
            try await app.testing().test(.POST, "login", beforeRequest: { req in
                try req.content.encode(["username": "anthony", "password": "correct horse battery", "next": "/links"], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.headers.first(name: .location) == "/login/code")
                #expect(res.headers.setCookie?[AuthenticateMiddleware.sessionCookie] == nil)
                pending = res.headers.setCookie?[WebController.pendingCookie]?.string ?? ""
            })
            #expect(!pending.isEmpty)
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(WebController.pendingCookie)=\(pending)")
            try await app.testing().test(.GET, "login/code", headers: headers) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("autocomplete=\"one-time-code\""))
                #expect(!res.body.string.contains("type=\"password\""))
            }
            try await app.testing().test(.POST, "login/code", headers: headers, beforeRequest: { req in
                try req.content.encode(["code": "000000"], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .unauthorized)
            })
            try await app.testing().test(.POST, "login/code", headers: headers, beforeRequest: { req in
                try req.content.encode(["code": TOTP.code(secret: secret) ?? ""], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.headers.first(name: .location) == "/links")
                let session = res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]
                // Remember me was left off.
                #expect(session?.string.hasPrefix(WebController.sessionOnlyPrefix) == true)
                #expect(session?.maxAge == nil)
                sessionValue = session?.string ?? ""
            })
            // The new session opens the page it was going to.
            var signedIn = HTTPHeaders()
            signedIn.add(name: .cookie, value: "\(AuthenticateMiddleware.sessionCookie)=\(sessionValue)")
            try await app.testing().test(.GET, "links", headers: signedIn) { res in
                #expect(res.status == .ok)
            }
            // Safari can submit the code form twice: the second gets the same session.
            try await app.testing().test(.POST, "login/code", headers: headers, beforeRequest: { req in
                try req.content.encode(["code": TOTP.code(secret: secret) ?? ""], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.headers.first(name: .location) == "/links")
                #expect(res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]?.string == sessionValue)
            })
            try await app.testing().test(.GET, "login/code", headers: headers) { res in
                #expect(res.headers.first(name: .location) == "/links")
            }
        }
    }
}
