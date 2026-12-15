@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

/// The Server pages' JSON (`/api/v1/web/admin/...`), called the way the React app calls it:
/// with the session cookie and `X-Attic-Web`.
struct AdminWeb {
    let app: Application
    let cookie: String

    struct Answer {
        var status: HTTPStatus
        var headers: HTTPHeaders = [:]
        /// The body as text, to check nothing secret is in it.
        var text: String
        var json: [String: Any]

        var reason: String { self.json["reason"] as? String ?? "" }
        subscript(key: String) -> Any? { self.json[key] }
        func object(_ key: String) -> [String: Any] { self.json[key] as? [String: Any] ?? [:] }
        func list(_ key: String) -> [[String: Any]] { self.json[key] as? [[String: Any]] ?? [] }
    }

    /// Signs in (as the owner unless told otherwise) and lets the Server pages open from the
    /// test's address, which doesn't count as home.
    static func signIn(_ app: Application, username: String = "anthony", password: String = "correct horse battery",
                       allowRemote: Bool = true) async throws -> AdminWeb {
        if allowRemote { try await app.settings.update { $0.remoteAdminAllowed = true } }
        return try await AdminWeb(app: app, cookie: WebSession.cookie(app, username: username, password: password))
    }

    func get(_ path: String) async throws -> Answer {
        try await self.send(.GET, path)
    }

    /// Sends `body` as JSON. `web: false` leaves out `X-Attic-Web`, as another site's form would.
    func send(_ method: HTTPMethod, _ path: String, _ body: [String: Any]? = nil, web: Bool = true) async throws -> Answer {
        var answer = Answer(status: .ok, text: "", json: [:])
        var headers = WebTests().cookieHeaders(self.cookie, web: web)
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        if data != nil { headers.contentType = .json }
        try await self.app.testing().test(method, "api/v1/web/admin/" + path, headers: headers, beforeRequest: { req in
            if let data { req.body = ByteBuffer(data: data) }
        }, afterResponse: { res in
            let text = res.body.string
            answer = Answer(status: res.status, headers: res.headers, text: text,
                            json: (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:])
        })
        return answer
    }
}
