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
            let admin = try await AdminWeb.signIn(app)
            let people = try await admin.get("people")
            #expect(people.status == .ok)
            let row = try #require(people.list("people").first { $0["username"] as? String == "riley" })
            let meter = row["meter"] as? [String: Any]
            #expect(meter?["level"] as? String == "warning")
            #expect(meter?["percent"] as? Int == 85)
            #expect((people["notice"] as? String)?.contains("85%") == true)
            let storage = try await admin.get("storage")
            let rileyRow = try #require(storage.list("rows").first { ($0["cells"] as? [String])?.first == "riley" })
            #expect((rileyRow["meter"] as? [String: Any])?["level"] as? String == "warning")
            #expect(rileyRow["meterColumn"] as? Int == 1)
        }
    }

    @Test func meterLevelsFollowTheQuotaWarnings() {
        #expect(WebController.Meter.quota(used: 10, of: nil, column: 0) == nil)
        #expect(WebController.Meter.quota(used: 10, of: 100, column: 2)?.level == "normal")
        #expect(WebController.Meter.quota(used: 96, of: 100, column: 2)?.level == "critical")
        #expect(WebController.Meter.quota(used: 150, of: 100, column: 2)?.percent == 100)
        #expect(AdminWebAPIController.Meter.quota(used: 96, of: 100)?.level == "critical")
        #expect(AdminWebAPIController.Meter.quota(used: 10, of: nil) == nil)
    }
}
