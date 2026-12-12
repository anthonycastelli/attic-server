import AtticAPI
@testable import AtticServer
import Testing
import VaporTesting

struct ServerInfoTests {
    @Test func serverInfoNeedsNoSignIn() async throws {
        try await withTestApp { app in
            try await app.testing().test(.GET, Endpoint.serverInfo) { res in
                #expect(res.status == .ok)
                let info = try res.content.decode(ServerInfo.self)
                #expect(info.serverID == app.identity.serverID)
                #expect(info.apiVersion == 1)
            }
        }
    }
}
