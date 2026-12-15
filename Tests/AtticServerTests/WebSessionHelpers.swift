@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

/// Signing in the way the React app does: JSON to `/api/v1/web/login`, with `X-Attic-Web`.
enum WebSession {
    struct Result {
        var status: HTTPStatus
        /// `signedIn` or `needsCode`, or the error's reason.
        var answer: String
        var next: String?
        var session: HTTPCookies.Value?
        var pending: HTTPCookies.Value?
    }

    static func signIn(
        _ app: Application, username: String = "anthony", password: String = "correct horse battery",
        next: String? = "/browse", remember: Bool = true, headers: HTTPHeaders = [:],
    ) async throws -> Result {
        var result = Result(status: .ok, answer: "")
        var sent = headers
        sent.add(name: "X-Attic-Web", value: "1")
        var body: [String: String] = ["username": username, "password": password]
        if let next { body["next"] = next }
        try await app.testing().test(.POST, "api/v1/web/login", headers: sent, beforeRequest: { req in
            try req.content.encode(LoginBody(username: username, password: password, next: next, remember: remember), as: .json)
        }, afterResponse: { res in
            let secure = headers.first(name: "X-Forwarded-Proto") == "https"
            let json = (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:]
            result = Result(
                status: res.status,
                answer: json["status"] as? String ?? json["reason"] as? String ?? "",
                next: json["next"] as? String,
                session: res.headers.setCookie?[secure ? AuthenticateMiddleware.secureSessionCookie : AuthenticateMiddleware.sessionCookie],
                pending: res.headers.setCookie?[secure ? WebController.securePendingCookie : WebController.pendingCookie],
            )
        })
        return result
    }

    struct LoginBody: Content {
        var username: String
        var password: String
        var next: String?
        var remember: Bool
    }

    /// The session cookie's value, for `WebTests.cookieHeaders`.
    static func cookie(_ app: Application, username: String = "anthony", password: String = "correct horse battery") async throws -> String {
        let result = try await self.signIn(app, username: username, password: password)
        #expect(result.status == .ok, "\(result.answer)")
        return result.session?.string ?? ""
    }
}
