import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting
import Fluent

/// Admin › People as pages, and invites redeemed in a browser.
@Suite(.serialized)
struct AdminPeopleWebTests {
    let web = WebTests()

    func adminCookie(_ app: Application) async throws -> String {
        _ = try await TestClient.owner(app)
        try await app.settings.update { $0.remoteAdminAllowed = true }
        return try await self.web.signIn(app)
    }

    func headers(_ cookie: String) -> HTTPHeaders {
        var headers = self.web.cookieHeaders(cookie)
        headers.add(name: "Sec-Fetch-Site", value: "same-origin")
        return headers
    }

    struct Result {
        var status: HTTPStatus
        var location: String?
        var body: String
        var cookie: String?
    }

    func get(_ app: Application, _ path: String, cookie: String? = nil) async throws -> Result {
        var result = Result(status: .ok, body: "")
        try await app.testing().test(.GET, path, headers: cookie.map { self.web.cookieHeaders($0) } ?? [:]) { res in
            result = Result(status: res.status, location: res.headers.first(name: .location), body: res.body.string)
        }
        return result
    }

    func post(_ app: Application, _ path: String, cookie: String? = nil, _ form: [String: String]) async throws -> Result {
        var result = Result(status: .ok, body: "")
        var headers: HTTPHeaders = cookie.map(self.headers) ?? ["Sec-Fetch-Site": "same-origin"]
        headers.replaceOrAdd(name: "Sec-Fetch-Site", value: "same-origin")
        try await app.testing().test(.POST, path, headers: headers, beforeRequest: { req in
            try req.content.encode(form, as: .urlEncodedForm)
        }) { res in
            result = Result(status: res.status, location: res.headers.first(name: .location), body: res.body.string,
                            cookie: res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]?.string)
        }
        return result
    }

    /// The `/join/<code>` link printed on the invite page.
    func joinPath(_ body: String) throws -> String {
        let range = try #require(body.range(of: #"/join/[A-Za-z0-9-]+"#, options: .regularExpression))
        return String(body[range].dropFirst())
    }

    @Test func anInviteMadeOnThePageIsRedeemedInABrowser() async throws {
        try await withTestApp { app in
            let cookie = try await self.adminCookie(app)
            #expect(try await self.get(app, "server/people/new", cookie: cookie).body.contains("Add a Person"))

            // Problems come back on the form, with what was typed.
            let bad = try await self.post(app, "server/people/new", cookie: cookie,
                                          ["displayName": "Sam Rivera", "username": "Sam Rivera!", "access": "invite", "quotaMode": "default"])
            #expect(bad.status == .badRequest)
            #expect(bad.body.contains("Usernames use"))
            #expect(bad.body.contains("value=\"Sam Rivera\""))

            let made = try await self.post(app, "server/people/new", cookie: cookie, [
                "displayName": "Sam Rivera", "username": "sam", "email": "sam@example.com", "role": "member",
                "quotaMode": "custom", "quotaGB": "50", "canSharePublic": "on", "access": "invite",
            ])
            #expect(made.status == .created)
            #expect(made.body.contains("Sam Rivera is added"))
            #expect(made.body.contains("data:image/svg+xml"))
            let user = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "sam").first())
            #expect(user.quotaBytes == 50_000_000_000)
            #expect(user.status == .invited)

            // The same username again is refused on the username field.
            let taken = try await self.post(app, "server/people/new", cookie: cookie,
                                            ["displayName": "Other Sam", "username": "sam", "access": "invite"])
            #expect(taken.status == .badRequest)
            #expect(taken.body.contains("is taken"))

            // In a browser: the Join page, then a password, then signed in.
            let join = try self.joinPath(made.body)
            let page = try await self.get(app, join)
            #expect(page.status == .ok)
            #expect(page.body.contains("Welcome to"))
            #expect(page.body.contains("attic://join"))
            let mismatch = try await self.post(app, join, ["displayName": "Sam R.", "email": "", "password": "a good long password", "confirm": "nope"])
            #expect(mismatch.status == .badRequest)
            #expect(mismatch.body.contains("match"))
            let joined = try await self.post(app, join, ["displayName": "Sam R.", "email": "sam@new.example.com",
                                                         "password": "a good long password", "confirm": "a good long password"])
            #expect(joined.status == .seeOther)
            #expect(joined.location == "/browse?welcome=1")
            #expect(joined.cookie?.isEmpty == false)
            let fresh = try #require(try await UserRecord.find(user.requireID(), on: app.db))
            #expect(fresh.status == .active)
            #expect(fresh.displayName == "Sam R.")
            #expect(fresh.email == "sam@new.example.com")
            _ = try await TestClient.login(app, username: "sam", password: "a good long password")

            // The code works once.
            #expect(try await self.get(app, join).status == .notFound)
        }
    }

    @Test func aPersonCanBeAddedWithAPasswordAndManaged() async throws {
        try await withTestApp { app in
            let cookie = try await self.adminCookie(app)
            let made = try await self.post(app, "server/people/new", cookie: cookie, [
                "displayName": "Riley", "username": "riley", "access": "password", "quotaMode": "none",
                "password": "riley's own password", "confirm": "riley's own password",
            ])
            #expect(made.status == .seeOther)
            let riley = try await TestClient.login(app, username: "riley", password: "riley's own password")
            let id = riley.tokens.user.id
            #expect(made.location == "/server/people/\(id)?created=password")
            let page = try await self.get(app, "server/people/\(id)", cookie: cookie)
            #expect(page.body.contains("Devices and sessions"))
            #expect(page.body.contains("Sign-in methods"))

            // Edit the profile and quota.
            let saved = try await self.post(app, "server/people/\(id)", cookie: cookie,
                                            ["displayName": "Riley Chen", "email": "riley@example.com", "quotaMode": "custom", "quotaGB": "1.5"])
            #expect(saved.status == .seeOther)
            var record = try #require(try await UserRecord.find(id, on: app.db))
            #expect(record.displayName == "Riley Chen")
            #expect(record.quotaBytes == 1_500_000_000)
            #expect(record.canSharePublic == false)
            let badQuota = try await self.post(app, "server/people/\(id)", cookie: cookie,
                                               ["displayName": "Riley Chen", "quotaMode": "custom", "quotaGB": "lots"])
            #expect(badQuota.status == .badRequest)

            // A sign-in link for someone who already has a password resets it in the browser.
            let code = try await self.post(app, "server/people/\(id)/code", cookie: cookie, [:])
            #expect(code.body.contains("New sign-in link"))
            #expect(try await self.get(app, try self.joinPath(code.body)).body.contains("Choose a New Password"))

            // Turning off signs them out.
            #expect(try await self.post(app, "server/people/\(id)/status", cookie: cookie, ["status": "off"]).status == .seeOther)
            #expect(try await riley.status(.GET, Endpoint.me) == .unauthorized)
            record = try #require(try await UserRecord.find(id, on: app.db))
            #expect(record.status == .disabled)
            _ = try await self.post(app, "server/people/\(id)/status", cookie: cookie, ["status": "on"])
            #expect(try #require(try await UserRecord.find(id, on: app.db)).status == .active)

            // Deleting asks for the username.
            #expect(try await self.get(app, "server/people/\(id)/delete", cookie: cookie).body.contains("Type <strong>riley</strong>"))
            #expect(try await self.post(app, "server/people/\(id)/delete", cookie: cookie, ["confirmUsername": "nope"]).status == .badRequest)
            let deleted = try await self.post(app, "server/people/\(id)/delete", cookie: cookie, ["confirmUsername": "riley"])
            #expect(deleted.status == .seeOther)
            #expect(try await UserRecord.find(id, on: app.db) == nil)
            let back = try #require(deleted.location)
            #expect(back.hasPrefix("/server?deleted="))
            #expect(try await self.get(app, String(back.dropFirst()), cookie: cookie).body.contains("account is deleted"))
        }
    }

    @Test func membersAndAdminsAreKeptToTheirLimits() async throws {
        try await withTestApp { app in
            let ownerCookie = try await self.adminCookie(app)
            let owner = try #require(try await UserRecord.query(on: app.db).filter(\.$role == .owner).first())
            _ = try await TestClient.member(app, username: "jordan")
            let jordan = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "jordan").first())
            jordan.role = .admin
            try await jordan.update(on: app.db)
            let adminCookie = try await AdminNetworkTests().signIn(app, username: "jordan", password: "another good password")

            // An admin can't make admins, or delete or turn off the owner.
            let made = try await self.post(app, "server/people/new", cookie: adminCookie,
                                           ["displayName": "Casey", "username": "casey", "role": "admin", "access": "invite"])
            #expect(made.status == .badRequest)
            #expect(made.body.contains("Only the owner can make admins"))
            #expect(try await self.get(app, "server/people/\(owner.requireID())/delete", cookie: adminCookie).status == .forbidden)
            #expect(try await self.post(app, "server/people/\(owner.requireID())/status", cookie: adminCookie, ["status": "off"]).status == .forbidden)
            #expect(try await self.post(app, "server/people/\(owner.requireID())", cookie: adminCookie, ["displayName": "X"]).status == .forbidden)
            // The owner can't delete themselves either.
            #expect(try await self.get(app, "server/people/\(owner.requireID())/delete", cookie: ownerCookie).status == .forbidden)

            // A member gets nothing.
            _ = try await TestClient.member(app, username: "riley")
            let memberCookie = try await AdminNetworkTests().signIn(app, username: "riley", password: "another good password")
            #expect(try await self.get(app, "server/people/new", cookie: memberCookie).status == .forbidden)

            // Cross-site posts are refused.
            var cross = self.web.cookieHeaders(ownerCookie)
            cross.add(name: "Sec-Fetch-Site", value: "cross-site")
            try await app.testing().test(.POST, "server/people/new", headers: cross, beforeRequest: { req in
                try req.content.encode(["displayName": "Eve", "username": "eve"], as: .urlEncodedForm)
            }) { res in #expect(res.status == .forbidden) }
        }
    }

    @Test func anUnknownInviteSaysItExpired() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let page = try await self.get(app, "join/NOPE-NOPE")
            #expect(page.status == .notFound)
            #expect(page.body.contains("This invite has expired"))
        }
    }
}
