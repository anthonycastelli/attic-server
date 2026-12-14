import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import VaporTesting

struct LinkPreferenceTests {
    static func days(_ link: ShareLinkDTO) -> Double? {
        link.expiresAt.map { $0.timeIntervalSinceNow / 86400 }
    }

    @Test func newPublicLinksUseThePersonsChoice() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            // Before choosing, the server's default applies.
            let start: LinkPreferencesDTO = try await client.send(.GET, Endpoint.myLinkPreferences)
            #expect(start.publicLinkExpiryDays == 30)
            #expect(start.maxLinkExpiryDays == 0)

            let saved: LinkPreferencesDTO = try await client.send(
                .PUT, Endpoint.myLinkPreferences, body: UpdateLinkPreferencesRequest(publicLinkExpiryDays: 90),
            )
            #expect(saved.publicLinkExpiryDays == 90)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(try (89.9...90.1).contains(#require(Self.days(link))))

            // Private links keep their own 7-day default.
            let secret = CreateShareLinkRequest(kind: .private, password: "lake-house")
            let other = try await client.upload(Data("y".utf8), name: "b.txt")
            let privateLink: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(other.id), body: secret, expect: .created)
            #expect(try (6.9...7.1).contains(#require(Self.days(privateLink))))
        }
    }

    @Test func neverExpiresWhenTheServerAllowsIt() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            try await app.settings.update { $0.maxLinkExpiryDays = 365 }
            let _: LinkPreferencesDTO = try await client.send(
                .PUT, Endpoint.myLinkPreferences, body: UpdateLinkPreferencesRequest(publicLinkExpiryDays: 0),
            )
            // Capped to the admin's limit while there is one.
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let capped: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(try (364.9...365.1).contains(#require(Self.days(capped))))

            try await app.settings.update { $0.maxLinkExpiryDays = 0 }
            let prefs: LinkPreferencesDTO = try await client.send(.GET, Endpoint.myLinkPreferences)
            #expect(prefs.publicLinkExpiryDays == 0)
            let other = try await client.upload(Data("y".utf8), name: "b.txt")
            let forever: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(other.id), body: ShareTests.publicLink, expect: .created)
            #expect(forever.expiresAt == nil)
        }
    }

    @Test func onlyTheOfferedChoicesAreAccepted() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let error = try await client.error(.PUT, Endpoint.myLinkPreferences, body: UpdateLinkPreferencesRequest(publicLinkExpiryDays: 45))
            #expect(error.error == .badRequest)
        }
    }

    @Test func theAccountPageSetsItToo() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let web = WebTests()
            let cookie = try await web.signIn(app)
            try await app.testing().test(.GET, "account", headers: web.cookieHeaders(cookie)) { res in
                let body = res.body.string
                #expect(body.contains("Public links expire"))
                #expect(body.contains(#"<option value="30" selected>"#))
                // No limit by default, so Never can be chosen.
                #expect(body.contains(#"<option value="0">Never"#))
            }
            try await app.testing().test(.POST, "account/link-expiry", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(["days": "0"], as: .urlEncodedForm)
            }) { res in
                #expect(res.headers.first(name: .location) == "/account?expirySaved=1")
            }
            try await app.testing().test(.GET, "account?expirySaved=1", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains(#"<option value="0" selected>Never"#))
            }
            try await app.settings.update { $0.maxLinkExpiryDays = 365 }
            try await app.testing().test(.GET, "account", headers: web.cookieHeaders(cookie)) { res in
                // Past the admin's 365-day limit.
                #expect(res.body.string.contains(#"<option value="0" disabled>Never"#))
            }
            try await app.testing().test(.POST, "account/link-expiry", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(["days": "90"], as: .urlEncodedForm)
            }) { res in
                #expect(res.headers.first(name: .location) == "/account?expirySaved=1")
            }
            #expect(try await UserRecord.query(on: app.db).filter(\.$username == "anthony").first()?.publicLinkExpiryDays == 90)
            try await app.testing().test(.GET, "account?expirySaved=1", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains(#"<option value="90" selected>"#))
            }
            try await app.testing().test(.POST, "account/link-expiry", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(["days": "45"], as: .urlEncodedForm)
            }) { res in
                #expect(res.status == .badRequest)
            }
        }
    }

    @Test func serversOnTheOldDefaultLimitAllowNever() async throws {
        try await withTestApp { app in
            try await app.settings.update { $0.maxLinkExpiryDays = 365 }
            try await LiftDefaultLinkLimit().prepare(on: app.db)
            let record = try #require(try await SettingRecord.find("server", on: app.db))
            let lifted = try JSONDecoder().decode(ServerSettings.self, from: Data(record.value.utf8))
            #expect(lifted.maxLinkExpiryDays == 0)

            // A limit the admin chose stays.
            try await app.settings.update { $0.maxLinkExpiryDays = 180 }
            try await LiftDefaultLinkLimit().prepare(on: app.db)
            let kept = try #require(try await SettingRecord.find("server", on: app.db))
            #expect(try JSONDecoder().decode(ServerSettings.self, from: Data(kept.value.utf8)).maxLinkExpiryDays == 180)
        }
    }
}
