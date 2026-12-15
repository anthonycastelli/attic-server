import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting
import Fluent

/// Server › People through the web app's JSON, and invites redeemed in a browser.
@Suite(.serialized)
struct AdminPeopleWebTests {
    let web = WebTests()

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

    /// The `/join/<code>` path of an invite's link.
    func joinPath(_ invite: [String: Any]) throws -> String {
        let url = try #require(URL(string: invite["joinURL"] as? String ?? ""))
        #expect(url.path.hasPrefix("/join/"))
        return String(url.path.dropFirst())
    }

    @Test func anInviteMadeInTheSheetIsRedeemedInABrowser() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let people = try await admin.get("people")
            #expect(people.status == .ok)
            #expect(people.object("defaultQuota")["mode"] as? String == "default")
            #expect(people["canMakeAdmins"] as? Bool == true)

            // Problems come back with a reason.
            let bad = try await admin.send(.POST, "people", ["displayName": "Sam Rivera", "username": "Sam Rivera!", "access": "invite", "quotaMode": "default"])
            #expect(bad.status == .badRequest)
            #expect(bad.reason.contains("Usernames use"))

            let made = try await admin.send(.POST, "people", [
                "displayName": "Sam Rivera", "username": "sam", "email": "sam@example.com", "role": "member",
                "quotaMode": "custom", "quotaGB": "50", "canSharePublic": true, "access": "invite",
            ])
            #expect(made.status == .created)
            #expect(made.headers.cacheControl?.noStore == true)
            let invite = made.object("invite")
            #expect(invite["isNew"] as? Bool == true)
            #expect(invite["personName"] as? String == "Sam Rivera")
            #expect((invite["qr"] as? String)?.hasPrefix("data:image/svg+xml") == true)
            #expect((invite["mailto"] as? String)?.hasPrefix("mailto:sam@example.com?subject=") == true)
            let user = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "sam").first())
            #expect(user.quotaBytes == 50_000_000_000)
            #expect(user.status == .invited)
            #expect(made["id"] as? String == user.id?.uuidString)

            // The code is shown once: the person's page doesn't have it.
            let code = try #require(invite["code"] as? String)
            let page = try await admin.get("people/\(try user.requireID())")
            #expect(page.status == .ok)
            #expect(!page.text.contains(code))
            #expect(page["inviteExpires"] != nil)

            // The same username again is refused.
            let taken = try await admin.send(.POST, "people", ["displayName": "Other Sam", "username": "sam", "access": "invite"])
            #expect(taken.status == .conflict)
            #expect(taken.reason.contains("is taken"))

            // In a browser: the Join page (the web app's, see JoinWebTests), then a password, then signed in.
            let join = try self.joinPath(invite)
            let joinPage = try await WebJSON.invite(app, path: join)
            #expect(joinPage.status == .ok)
            #expect(joinPage["isReset"] as? Bool == false)
            #expect((joinPage["appURL"] as? String)?.hasPrefix("attic://join") == true)
            let mismatch = try await WebJSON.join(app, path: join, ["displayName": "Sam R.", "email": "", "password": "a good long password", "confirm": "nope"])
            #expect(mismatch.status == .badRequest)
            #expect(mismatch.reason?.contains("match") == true)
            let joined = try await WebJSON.join(app, path: join, ["displayName": "Sam R.", "email": "sam@new.example.com",
                                                                  "password": "a good long password", "confirm": "a good long password"])
            #expect(joined.status == .ok)
            #expect(joined["next"] as? String == "/browse")
            #expect(joined.session?.isEmpty == false)
            let fresh = try #require(try await UserRecord.find(user.requireID(), on: app.db))
            #expect(fresh.status == .active)
            #expect(fresh.displayName == "Sam R.")
            #expect(fresh.email == "sam@new.example.com")
            _ = try await TestClient.login(app, username: "sam", password: "a good long password")

            // The code works once.
            #expect(try await WebJSON.invite(app, path: join).status == .notFound)
        }
    }

    @Test func aPersonCanBeAddedWithAPasswordAndManaged() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let short = try await admin.send(.POST, "people", [
                "displayName": "Riley", "username": "riley", "access": "password", "quotaMode": "none",
                "password": "short", "confirm": "short",
            ])
            #expect(short.status == .badRequest)
            let made = try await admin.send(.POST, "people", [
                "displayName": "Riley", "username": "riley", "access": "password", "quotaMode": "none",
                "password": "riley's own password", "confirm": "riley's own password",
            ])
            #expect(made.status == .created)
            #expect(made["invite"] == nil)
            #expect(!made.text.contains("riley's own password"))
            let riley = try await TestClient.login(app, username: "riley", password: "riley's own password")
            let id = riley.tokens.user.id
            #expect(made["id"] as? String == id.uuidString)
            let page = try await admin.get("people/\(id)")
            #expect(page.object("person")["username"] as? String == "riley")
            #expect(page.list("devices").count == 1)
            #expect(page.list("methods").first?["name"] as? String == "Password")
            #expect(page.object("can")["delete"] as? Bool == true)
            #expect(page.object("deletion")["trashDays"] as? Int == 30)

            // Edit the profile and quota.
            let saved = try await admin.send(.PATCH, "people/\(id)",
                                             ["displayName": "Riley Chen", "email": "riley@example.com", "quotaMode": "custom", "quotaGB": "1.5", "canSharePublic": false])
            #expect(saved.status == .ok)
            #expect(saved.object("person")["name"] as? String == "Riley Chen")
            var record = try #require(try await UserRecord.find(id, on: app.db))
            #expect(record.displayName == "Riley Chen")
            #expect(record.quotaBytes == 1_500_000_000)
            #expect(record.canSharePublic == false)
            let badQuota = try await admin.send(.PATCH, "people/\(id)", ["displayName": "Riley Chen", "quotaMode": "custom", "quotaGB": "lots"])
            #expect(badQuota.status == .badRequest)
            #expect(badQuota.reason.contains("storage limit"))
            #expect(try await admin.send(.PATCH, "people/\(id)", ["displayName": "  "]).status == .badRequest)

            // A sign-in link for someone who already has a password resets it in the browser.
            let code = try await admin.send(.POST, "people/\(id)/invite")
            #expect(code.status == .ok)
            #expect(code["isReset"] as? Bool == true)
            #expect(try await WebJSON.invite(app, path: try self.joinPath(code.json))["isReset"] as? Bool == true)

            // Turning off signs them out.
            #expect(try await admin.send(.POST, "people/\(id)/status", ["status": "off"]).status == .noContent)
            #expect(try await riley.status(.GET, Endpoint.me) == .unauthorized)
            record = try #require(try await UserRecord.find(id, on: app.db))
            #expect(record.status == .disabled)
            #expect(try await admin.send(.POST, "people/\(id)/status", ["status": "on"]).status == .noContent)
            #expect(try #require(try await UserRecord.find(id, on: app.db)).status == .active)

            // Signing out one device, then every device.
            let again = try await TestClient.login(app, username: "riley", password: "riley's own password")
            let devices = try await admin.get("people/\(id)").list("devices")
            let device = try #require(devices.first?["id"] as? String)
            #expect(try await admin.send(.DELETE, "people/\(id)/devices/\(device)").status == .noContent)
            #expect(try await again.status(.GET, Endpoint.me) == .unauthorized)
            #expect(try await admin.send(.DELETE, "people/\(id)/devices/\(UUID())").status == .notFound)
            #expect(try await admin.send(.DELETE, "people/\(id)/devices").status == .noContent)

            // Deleting asks for the username.
            #expect(try await admin.send(.POST, "people/\(id)/delete", ["confirmUsername": "nope"]).status == .badRequest)
            #expect(try await admin.send(.POST, "people/\(id)/delete", ["confirmUsername": "riley"]).status == .noContent)
            #expect(try await UserRecord.find(id, on: app.db) == nil)
            #expect(try await admin.get("people/\(id)").status == .notFound)
        }
    }

    @Test func membersAndAdminsAreKeptToTheirLimits() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let owner = try await AdminWeb.signIn(app)
            let ownerRecord = try #require(try await UserRecord.query(on: app.db).filter(\.$role == .owner).first())
            let ownerID = try ownerRecord.requireID()
            _ = try await TestClient.member(app, username: "jordan")
            let jordan = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "jordan").first())
            jordan.role = .admin
            try await jordan.update(on: app.db)
            let admin = try await AdminWeb.signIn(app, username: "jordan", password: "another good password")

            // An admin can't make admins, or delete, turn off or edit the owner.
            let made = try await admin.send(.POST, "people", ["displayName": "Casey", "username": "casey", "role": "admin", "access": "invite"])
            #expect(made.status == .forbidden)
            #expect(made.reason.contains("Only the owner can make admins"))
            #expect(try await admin.get("people")["canMakeAdmins"] as? Bool == false)
            let ownerPage = try await admin.get("people/\(ownerID)")
            #expect(ownerPage.object("can")["edit"] as? Bool == false)
            #expect(ownerPage["deletion"] == nil)
            #expect(try await admin.send(.POST, "people/\(ownerID)/delete", ["confirmUsername": "anthony"]).status == .forbidden)
            #expect(try await admin.send(.POST, "people/\(ownerID)/status", ["status": "off"]).status == .forbidden)
            #expect(try await admin.send(.PATCH, "people/\(ownerID)", ["displayName": "X"]).status == .forbidden)
            #expect(try await admin.send(.POST, "people/\(ownerID)/invite").status == .forbidden)
            #expect(try await admin.send(.POST, "people/\(ownerID)/password",
                                         ["password": "a brand new password", "confirm": "a brand new password"]).status == .forbidden)
            // The owner can't delete themselves either.
            #expect(try await owner.send(.POST, "people/\(ownerID)/delete", ["confirmUsername": "anthony"]).status == .forbidden)
            #expect(try await UserRecord.find(ownerID, on: app.db) != nil)

            // A member gets nothing.
            _ = try await TestClient.member(app, username: "riley")
            let member = try await AdminWeb.signIn(app, username: "riley", password: "another good password")
            #expect(try await member.get("people").status == .forbidden)
            #expect(try await member.send(.POST, "people", ["displayName": "Eve", "username": "eve"]).status == .forbidden)

            // Changes signed only by the cookie (another site's form) are refused.
            #expect(try await owner.send(.POST, "people", ["displayName": "Eve", "username": "eve"], web: false).status == .unauthorized)
            #expect(try await UserRecord.query(on: app.db).filter(\.$username == "eve").first() == nil)

            // Away from home, the console stays closed unless the owner allows it.
            try await app.settings.update { $0.remoteAdminAllowed = false }
            #expect(try await owner.get("people").status == .notFound)
        }
    }
}
