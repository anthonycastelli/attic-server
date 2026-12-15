import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

/// The web app's endpoints answered as JSON, called the way the React app calls them
/// (always with `X-Attic-Web`).
enum WebJSON {
    struct Answer {
        var status: HTTPStatus
        var json: [String: Any]
        var body: String
        var headers: HTTPHeaders
        /// The session cookie it set, if any.
        var session: String?

        subscript(key: String) -> Any? { self.json[key] }
        var code: String? { self.json["code"] as? String }
        var reason: String? { self.json["reason"] as? String }
    }

    static func send(
        _ app: Application, _ method: HTTPMethod, _ path: String, headers: HTTPHeaders = [:], body: [String: Any]? = nil,
        webHeader: Bool = true,
    ) async throws -> Answer {
        var sent = headers
        if webHeader { sent.replaceOrAdd(name: "X-Attic-Web", value: "1") }
        var answer = Answer(status: .ok, json: [:], body: "", headers: [:])
        try await app.testing().test(method, path, headers: sent, beforeRequest: { req in
            if let body {
                req.headers.contentType = .json
                req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: body))
            }
        }, afterResponse: { res in
            let cookies = res.headers.setCookie
            answer = Answer(
                status: res.status,
                json: (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:],
                body: res.body.string,
                headers: res.headers,
                session: cookies?[AuthenticateMiddleware.sessionCookie]?.string ?? cookies?[AuthenticateMiddleware.secureSessionCookie]?.string,
            )
        })
        return answer
    }

    static func get(_ app: Application, _ path: String, headers: HTTPHeaders = [:]) async throws -> Answer {
        try await self.send(app, .GET, path, headers: headers)
    }

    /// A share link's page as the app loads it: `/files/<token>` or `/files/<token>/i/<item>`.
    static func link(_ app: Application, _ token: String, item: UUID? = nil, headers: HTTPHeaders = [:]) async throws -> Answer {
        try await self.get(app, "api/v1/web/links/\(token)" + (item.map { "/items/\($0.uuidString)" } ?? ""), headers: headers)
    }

    /// An invite's page as the app loads it.
    static func invite(_ app: Application, path: String) async throws -> Answer {
        try await self.get(app, "api/v1/web/" + path)
    }

    /// Redeems an invite as the Join page does.
    static func join(_ app: Application, path: String, _ form: [String: String]) async throws -> Answer {
        try await self.send(app, .POST, "api/v1/web/" + path, headers: ["Sec-Fetch-Site": "same-origin"], body: form)
    }
}

/// Joining from an invite in a browser: `/join/<code>` is the web app's page, fed by `JoinAPI`.
@Suite struct JoinWebTests {
    @Test func anInviteIsRedeemedInABrowser() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let (user, code) = try await app.accounts.createUser(AdminCreateUserRequest(username: "sam", displayName: "Sam Rivera",
                                                                                         email: "sam@example.com"))
            // The page itself is the app.
            try await app.testing().test(.GET, "join/\(code)") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("<div id=\"root\">"))
            }
            let page = try await WebJSON.invite(app, path: "join/\(code)")
            #expect(page.status == .ok)
            #expect(page["isReset"] as? Bool == false)
            #expect(page["username"] as? String == "sam")
            #expect(page["displayName"] as? String == "Sam Rivera")
            #expect(page["email"] as? String == "sam@example.com")
            #expect((page["appURL"] as? String)?.hasPrefix("attic://join") == true)

            // Problems name the field.
            let mismatch = try await WebJSON.join(app, path: "join/\(code)", [
                "displayName": "Sam R.", "email": "", "password": "a good long password", "confirm": "nope",
            ])
            #expect(mismatch.status == .badRequest)
            #expect(mismatch.reason?.contains("match") == true)
            #expect(mismatch.code == "confirm")
            let badEmail = try await WebJSON.join(app, path: "join/\(code)", [
                "displayName": "Sam R.", "email": "not an email", "password": "a good long password", "confirm": "a good long password",
            ])
            #expect(badEmail.code == "email")
            let short = try await WebJSON.join(app, path: "join/\(code)", ["displayName": "Sam", "password": "short", "confirm": "short"])
            #expect(short.code == "password")

            // Only from Attic's own pages.
            let forged = try await WebJSON.send(app, .POST, "api/v1/web/join/\(code)", body: [
                "displayName": "Sam R.", "password": "a good long password", "confirm": "a good long password",
            ], webHeader: false)
            #expect(forged.status == .forbidden)

            let joined = try await WebJSON.join(app, path: "join/\(code)", [
                "displayName": "Sam R.", "email": "sam@new.example.com", "password": "a good long password", "confirm": "a good long password",
            ])
            #expect(joined.status == .ok)
            #expect(joined["next"] as? String == "/browse")
            #expect(joined.session?.isEmpty == false)
            let fresh = try #require(try await UserRecord.find(user.requireID(), on: app.db))
            #expect(fresh.status == .active)
            #expect(fresh.displayName == "Sam R.")
            #expect(fresh.email == "sam@new.example.com")
            _ = try await TestClient.login(app, username: "sam", password: "a good long password")

            // The code works once.
            let again = try await WebJSON.invite(app, path: "join/\(code)")
            #expect(again.status == .notFound)
            #expect(again.code == "inviteExpired")
        }
    }

    @Test func aNewCodeForSomeoneWithAPasswordResetsIt() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let riley = try await TestClient.member(app, username: "riley")
            let record = try #require(try await UserRecord.find(riley.tokens.user.id, on: app.db))
            let code = try await app.accounts.resetInvite(record)
            let page = try await WebJSON.invite(app, path: "join/\(code)")
            #expect(page["isReset"] as? Bool == true)
        }
    }

    @Test func anUnknownInviteSaysItExpired() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let page = try await WebJSON.invite(app, path: "join/NOPE-NOPE")
            #expect(page.status == .notFound)
            #expect(page.code == "inviteExpired")
            #expect(page.reason?.contains("Invite links work once") == true)
        }
    }
}
