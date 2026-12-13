import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite(.serialized)
struct AdminQuotaTests {
    @Test func thePeopleListShowsQuotaUse() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let riley = try await TestClient.member(app, username: "riley", quota: 1000)
            _ = try await riley.upload(Data(repeating: 1, count: 850), name: "big.bin")
            let web = WebTests()
            let cookie = try await web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            try await app.testing().test(.GET, "server", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("class=\"quota-bar warning\""))
                #expect(res.body.string.contains("aria-valuenow=\"85\""))
            }
            try await app.testing().test(.GET, "server/storage", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("quota-bar warning"))
            }
        }
    }

    @Test func meterLevelsFollowTheQuotaWarnings() {
        #expect(WebController.Meter.quota(used: 10, of: nil, column: 0) == nil)
        #expect(WebController.Meter.quota(used: 10, of: 100, column: 2)?.level == "normal")
        #expect(WebController.Meter.quota(used: 96, of: 100, column: 2)?.level == "critical")
        #expect(WebController.Meter.quota(used: 150, of: 100, column: 2)?.percent == 100)
    }
}
