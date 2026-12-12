@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite struct SessionCookieTests {
    let web = WebTests()

    func signIn(_ app: Application, headers: HTTPHeaders = [:]) async throws -> HTTPCookies.Value? {
        var cookie: HTTPCookies.Value?
        try await app.testing().test(.POST, "login", headers: headers, beforeRequest: { req in
            try req.content.encode(["username": "anthony", "password": "correct horse battery", "next": "/browse"], as: .urlEncodedForm)
        }, afterResponse: { res in
            cookie = res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]
        })
        return cookie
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
}
