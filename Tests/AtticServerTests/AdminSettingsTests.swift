import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

/// Server › Settings: the setup wizard's choices, changed after setup.
@Suite(.serialized)
struct AdminSettingsTests {
    let web = WebTests()

    func form(_ fields: [String: Any]) -> [String: Any] {
        var all: [String: Any] = [
            "name": "Attic", "timeZone": "UTC", "quota": "200 GB", "versions": 10, "trashDays": 30,
            "links": true, "linkDays": 30, "maxLinkDays": 365, "mcp": true,
            "smtpHost": "", "smtpPort": 587, "smtpUser": "", "smtpPassword": "", "smtpFrom": "",
        ]
        all.merge(fields) { $1 }
        return all
    }

    @Test func aNewDefaultQuotaMovesPeopleOnTheOldOne() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley", quota: 200_000_000_000)
            _ = try await TestClient.member(app, username: "june", quota: 50_000_000_000)
            let admin = try await AdminWeb.signIn(app)

            let page = try await admin.get("settings")
            #expect(page.status == .ok)
            #expect(page.object("values")["quota"] as? String == "200 GB")
            #expect(page["onDefault"] as? Int == 1)
            #expect(page["currentDefault"] as? String == "200 GB")
            #expect((page["timeZones"] as? [String])?.contains("UTC") == true)

            let saved = try await admin.send(.PUT, "settings", self.form(["quota": "1 TB", "moveOnDefault": true, "name": "Home Attic", "versions": 5]))
            #expect(saved.status == .ok)
            #expect(saved.object("values")["quota"] as? String == "1 TB")
            #expect(saved.object("values")["name"] as? String == "Home Attic")
            let settings = try await app.settings.current()
            #expect(settings.defaultQuotaBytes == 1_000_000_000_000)
            #expect(settings.name == "Home Attic")
            #expect(settings.versionsToKeep == 5)
            let quotas = try await UserRecord.query(on: app.db).all().reduce(into: [String: Int64?]()) { $0[$1.username] = $1.quotaBytes }
            #expect(quotas["riley"] == 1_000_000_000_000)
            #expect(quotas["june"] == 50_000_000_000)
            #expect(quotas["anthony"] == .some(nil))
        }
    }

    @Test func leavingTheBoxUncheckedKeepsPeopleWhereTheyAre() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley", quota: 200_000_000_000)
            let admin = try await AdminWeb.signIn(app)
            #expect(try await admin.send(.PUT, "settings", self.form(["quota": "", "moveOnDefault": false])).status == .ok)
            #expect(try await app.settings.current().defaultQuotaBytes == nil)
            #expect(try await UserRecord.query(on: app.db).filter(\.$username == "riley").first()?.quotaBytes == 200_000_000_000)
        }
    }

    @Test func badValuesSayWhyAndChangeNothing() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let bad = try await admin.send(.PUT, "settings", self.form(["quota": "lots", "name": "Typed Name"]))
            #expect(bad.status == .badRequest)
            #expect(bad.reason.contains("200 GB or 1 TB"))
            #expect(try await admin.send(.PUT, "settings", self.form(["linkDays": 400, "maxLinkDays": 365])).status == .badRequest)
            #expect(try await admin.send(.PUT, "settings", self.form(["smtpHost": "smtp.example.com", "smtpFrom": "nobody"])).status == .badRequest)
            #expect(try await app.settings.current().name == "Attic")
        }
    }

    @Test func aBlankPasswordKeepsTheSavedOne() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let mail: [String: Any] = ["smtpHost": "smtp.example.com", "smtpUser": "attic", "smtpFrom": "attic@example.com"]
            let first = try await admin.send(.PUT, "settings", self.form(mail.merging(["smtpPassword": "secret-mail-password"]) { $1 }))
            #expect(first["hasSMTPPassword"] as? Bool == true)
            #expect(!first.text.contains("secret-mail-password"))
            let sealed = try #require(try await app.settings.current().smtp?.sealedPassword)
            // Neither the password nor its sealed form ever comes back.
            let page = try await admin.get("settings")
            #expect(!page.text.contains("secret-mail-password"))
            #expect(!page.text.contains(sealed))
            _ = try await admin.send(.PUT, "settings", self.form(mail.merging(["smtpPort": 465]) { $1 }))
            let smtp = try await app.settings.current().smtp
            #expect(smtp?.sealedPassword == sealed)
            #expect(smtp?.port == 465)
            _ = try await admin.send(.PUT, "settings", self.form(mail.merging(["removeSMTPPassword": true]) { $1 }))
            #expect(try await app.settings.current().smtp?.sealedPassword == nil)
            _ = try await admin.send(.PUT, "settings", self.form([:]))
            #expect(try await app.settings.current().smtp == nil)
        }
    }

    @Test func membersCantSeeOrChangeSettings() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley")
            let member = try await AdminWeb.signIn(app, username: "riley", password: "another good password")
            #expect(!member.cookie.isEmpty)
            #expect(try await member.get("settings").status == .forbidden)
            #expect(try await member.send(.PUT, "settings", self.form(["quota": "1 TB"])).status == .forbidden)
            #expect(try await app.settings.current().defaultQuotaBytes == 200_000_000_000)
        }
    }

    @Test func quotasReadInGigabytesOrTerabytes() {
        #expect(AdminWebAPIController.parseQuota("200") == .some(200_000_000_000))
        #expect(AdminWebAPIController.parseQuota("200 GB") == .some(200_000_000_000))
        #expect(AdminWebAPIController.parseQuota("1tb") == .some(1_000_000_000_000))
        #expect(AdminWebAPIController.parseQuota("1,5 TB") == .some(1_500_000_000_000))
        #expect(AdminWebAPIController.parseQuota("  ") == .some(nil))
        #expect(AdminWebAPIController.parseQuota("-5") == nil)
        #expect(AdminWebAPIController.parseQuota("lots") == nil)
        #expect(AdminWebAPIController.quotaText(1_000_000_000_000) == "1 TB")
        #expect(AdminWebAPIController.quotaText(200_000_000_000) == "200 GB")
        #expect(AdminWebAPIController.quotaText(1_500_000_000_000) == "1500 GB")
    }

    @Test func oldAdminAddressesRedirectToServer() async throws {
        try await withTestApp { app in
            for (old, new) in [("admin", "/server"), ("admin/settings", "/server/settings"),
                               ("admin/people/new?x=1", "/server/people/new?x=1")] {
                try await app.testing().test(.GET, old) { res in
                    #expect(res.status == .movedPermanently)
                    #expect(res.headers.first(name: .location) == new)
                }
            }
        }
    }

    @Test func theSectionIsCalledServer() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await self.web.signIn(app)
            try await app.testing().test(.GET, "browse", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("<span>Server</span>"))
                #expect(!res.body.string.contains("<span>Admin</span>"))
            }
        }
    }
}
