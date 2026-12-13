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

    func form(_ fields: [String: String]) -> [String: String] {
        var all = [
            "name": "Attic", "timeZone": "UTC", "quota": "200 GB", "versions": "10", "trashDays": "30",
            "links": "on", "linkDays": "30", "maxLinkDays": "365", "mcp": "on",
            "smtpHost": "", "smtpPort": "587", "smtpUser": "", "smtpPassword": "", "smtpFrom": "",
        ]
        all.merge(fields) { $1 }
        return all
    }

    @Test func aNewDefaultQuotaMovesPeopleOnTheOldOne() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley", quota: 200_000_000_000)
            _ = try await TestClient.member(app, username: "june", quota: 50_000_000_000)
            let cookie = try await self.web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }

            try await app.testing().test(.GET, "server/settings", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("value=\"200 GB\""))
                #expect(res.body.string.contains("move the person on the current default (200 GB)"))
                #expect(res.body.string.contains("chip current\" href=\"/server/settings\""))
            }
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(["quota": "1 TB", "moveOnDefault": "on", "name": "Home Attic", "versions": "5"]), as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "/server/settings?saved=1")
            })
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
            let cookie = try await self.web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(["quota": ""]), as: .urlEncodedForm)
            })
            #expect(try await app.settings.current().defaultQuotaBytes == nil)
            #expect(try await UserRecord.query(on: app.db).filter(\.$username == "riley").first()?.quotaBytes == 200_000_000_000)
        }
    }

    @Test func badValuesShowAnErrorAndKeepWhatWasTyped() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await self.web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(["quota": "lots", "name": "Typed Name"]), as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .badRequest)
                #expect(res.body.string.contains("200 GB or 1 TB"))
                #expect(res.body.string.contains("value=\"Typed Name\""))
            })
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(["linkDays": "400", "maxLinkDays": "365"]), as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .badRequest)
            })
            #expect(try await app.settings.current().name == "Attic")
        }
    }

    @Test func aBlankPasswordKeepsTheSavedOne() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let cookie = try await self.web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            let mail = ["smtpHost": "smtp.example.com", "smtpUser": "attic", "smtpFrom": "attic@example.com"]
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(mail.merging(["smtpPassword": "secret"]) { $1 }), as: .urlEncodedForm)
            })
            let sealed = try await app.settings.current().smtp?.sealedPassword
            #expect(sealed != nil)
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(mail.merging(["smtpPort": "465"]) { $1 }), as: .urlEncodedForm)
            })
            let smtp = try await app.settings.current().smtp
            #expect(smtp?.sealedPassword == sealed)
            #expect(smtp?.port == 465)
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form([:]), as: .urlEncodedForm)
            })
            #expect(try await app.settings.current().smtp == nil)
        }
    }

    @Test func membersCantSeeOrChangeSettings() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley")
            try await app.settings.update { $0.remoteAdminAllowed = true }
            var cookie = ""
            try await app.testing().test(.POST, "login", beforeRequest: { req in
                try req.content.encode(["username": "riley", "password": "another good password", "next": "/browse"], as: .urlEncodedForm)
            }, afterResponse: { res in
                cookie = res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]?.string ?? ""
            })
            #expect(!cookie.isEmpty)
            try await app.testing().test(.GET, "server/settings", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.status == .forbidden)
            }
            try await app.testing().test(.POST, "server/settings", headers: self.web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(self.form(["quota": "1 TB"]), as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .forbidden)
            })
            #expect(try await app.settings.current().defaultQuotaBytes == 200_000_000_000)
        }
    }

    @Test func quotasReadInGigabytesOrTerabytes() {
        #expect(AdminWebController.parseQuota("200") == .some(200_000_000_000))
        #expect(AdminWebController.parseQuota("200 GB") == .some(200_000_000_000))
        #expect(AdminWebController.parseQuota("1tb") == .some(1_000_000_000_000))
        #expect(AdminWebController.parseQuota("1,5 TB") == .some(1_500_000_000_000))
        #expect(AdminWebController.parseQuota("  ") == .some(nil))
        #expect(AdminWebController.parseQuota("-5") == nil)
        #expect(AdminWebController.parseQuota("lots") == nil)
        #expect(AdminWebController.quotaText(1_000_000_000_000) == "1 TB")
        #expect(AdminWebController.quotaText(200_000_000_000) == "200 GB")
        #expect(AdminWebController.quotaText(1_500_000_000_000) == "1500 GB")
    }

    @Test func returnOnTheUnlockStepContinuesRatherThanRestores() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, "setup/unlock") { res in
                let page = res.body.string
                // Browsers submit with the first submit button in the form.
                let actions = try #require(page.range(of: "<div class=\"setup-actions\">"))
                let firstButton = try #require(page.range(of: "<button", range: actions.upperBound ..< page.endIndex))
                let tag = page[firstButton.lowerBound...].prefix(while: { $0 != ">" })
                #expect(tag.contains("class=\"primary\""))
                #expect(!tag.contains("restore"))
            }
        }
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
