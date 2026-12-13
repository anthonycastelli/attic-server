import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import VaporTesting

struct StorageMeterTests {
    @Test func someoneWithoutAQuotaSeesTheServersDisk() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let me: UserDTO = try await owner.send(.GET, Endpoint.me)
            #expect(me.quotaBytes == nil)
            let available = try #require(me.availableBytes)
            #expect(available > 0)
            #expect(me.storageTotalBytes == me.usedBytes + available)
            #expect(me.storageFraction != nil)
        }
    }

    @Test func aQuotaCapsWhatsAvailable() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia", quota: 1000)
            _ = try await mia.upload(Data(repeating: 1, count: 850), name: "notes.bin")
            let me: UserDTO = try await mia.send(.GET, Endpoint.me)
            #expect(me.availableBytes == 150)
            #expect(me.storageTotalBytes == 1000)
            #expect(me.storageLevel == .warning)
        }
    }

    @Test func theSidebarMeterTurnsColorAsItFills() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let web = WebTests()
            let cookie = try await web.signIn(app)
            try await app.testing().test(.GET, "account", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains(#"class="meter normal""#))
                #expect(!res.body.string.contains("storage-warning"))
            }
            _ = try await owner.upload(Data(repeating: 1, count: 960), name: "big.bin")
            try await UserRecord.query(on: app.db).filter(\.$username == "anthony").set(\.$quotaBytes, to: 1000).update()
            try await app.testing().test(.GET, "account", headers: web.cookieHeaders(cookie)) { res in
                let body = res.body.string
                #expect(body.contains(#"class="meter critical""#))
                #expect(body.contains("960 bytes of 1 KB"))
                #expect(body.contains(#"<span class="storage-warning critical">Almost full · 96%</span>"#))
            }
        }
    }
}
