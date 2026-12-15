import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

/// Server › Network: every away-from-home choice from setup can be made, changed or
/// removed afterwards, and nothing secret comes back to the page.
struct AdminNetworkTests {
    func signIn(_ app: Application, username: String, password: String) async throws -> String {
        try await WebSession.signIn(app, username: username, password: password).session?.string ?? ""
    }

    /// Saves a network choice; answers with the page after it (or the reason it failed).
    func save(_ admin: AdminWeb, _ form: [String: Any]) async throws -> AdminWeb.Answer {
        try await admin.send(.PUT, "network", form)
    }

    func serverInfo(_ app: Application) async throws -> ServerInfo {
        var info: ServerInfo?
        try await app.testing().test(.GET, Endpoint.serverInfo) { res in info = try res.content.decode(ServerInfo.self) }
        return try #require(info)
    }

    @Test func anAdminSetsUpChangesAndRemovesEachRemoteOption() async throws {
        try await withTestApp { app in
            let fake = SetupTests.FakeCloudflare(eventLoop: app.eventLoopGroup.any())
            app.clients.use { _ in fake }
            _ = try await TestClient.owner(app)
            try await app.settings.update {
                $0.lanURL = "http://intersect.local:8080"
                $0.setupComplete = true
            }
            let admin = try await AdminWeb.signIn(app)
            var page = try await admin.get("network")
            #expect(page.status == .ok)
            #expect(page["mode"] as? String == "home")
            #expect(page.object("status")["title"] as? String == "Home only")
            #expect(page["homeAddress"] as? String == "http://intersect.local:8080")

            // Own proxy: only an HTTPS address.
            #expect(try await self.save(admin, ["remoteMode": "own-proxy", "remoteProxyURL": "http://files.example.com"]).status == .badRequest)
            page = try await self.save(admin, ["remoteMode": "own-proxy", "remoteProxyURL": "https://files.example.com"])
            #expect(page.status == .ok)
            #expect(page["proxyURL"] as? String == "https://files.example.com")
            #expect(try await app.settings.current().publicBaseURL?.host() == "files.example.com")
            #expect(try await self.serverInfo(app).remoteURL?.absoluteString == "https://files.example.com")

            // Cloudflare: a tunnel and a record, with the token sealed and never shown.
            page = try await self.save(admin, ["remoteMode": "cloudflare", "apiToken": "cf-token", "publicHostname": "Attic.Example.com"])
            #expect(page.status == .ok)
            var settings = try await app.settings.current()
            let cloudflare = try #require(settings.cloudflare)
            #expect(settings.remoteURL == "https://attic.example.com")
            #expect(cloudflare.sealedToken != "cf-token")
            #expect(try app.identity.open(cloudflare.sealedToken) == "cf-token")
            #expect(fake.calls.filter { $0 == "POST /accounts/a1/cfd_tunnel" }.count == 1)
            #expect(try await self.serverInfo(app).remoteURL?.absoluteString == "https://attic.example.com")
            page = try await admin.get("network")
            #expect(page["cloudflareHost"] as? String == "attic.example.com")
            #expect(page["hasCloudflareToken"] as? Bool == true)
            #expect(!page.text.contains("cf-token"))
            #expect(!page.text.contains(cloudflare.sealedToken))
            #expect(!page.text.contains("connector-token"))
            #expect(page.text.contains("tunnel"))

            // The same address with a new token keeps the tunnel and replaces the token.
            #expect(try await self.save(admin, ["remoteMode": "cloudflare", "apiToken": "cf-token-2", "publicHostname": "attic.example.com"]).status == .ok)
            settings = try await app.settings.current()
            #expect(try app.identity.open(settings.cloudflare?.sealedToken ?? "") == "cf-token-2")
            #expect(settings.cloudflare?.tunnelID == cloudflare.tunnelID)
            // Blank keeps it too.
            #expect(try await self.save(admin, ["remoteMode": "cloudflare", "publicHostname": "attic.example.com"]).status == .ok)
            #expect(try app.identity.open(try await app.settings.current().cloudflare?.sealedToken ?? "") == "cf-token-2")
            #expect(fake.calls.filter { $0 == "POST /accounts/a1/cfd_tunnel" }.count == 1)
            #expect(!fake.calls.contains("DELETE /accounts/a1/cfd_tunnel/t1234567"))

            // A short domain Attic added in Cloudflare goes with the tunnel; others stay.
            try await app.settings.update {
                $0.setShortLinkDomains([.init(host: "atc.li", zoneID: "z1", dnsRecordID: "r2"), .init(host: "go.example.net")])
            }

            // Switching to Tailscale removes the tunnel and its records first.
            #expect(try await self.save(admin, ["remoteMode": "tailscale", "authKey": "nope", "tailnetName": "attic.tail1234.ts.net"]).status == .badRequest)
            #expect(try await app.settings.current().cloudflare != nil)
            page = try await self.save(admin, ["remoteMode": "tailscale", "authKey": "tskey-auth-secret", "tailnetName": "attic.tail1234.ts.net"])
            #expect(page.status == .ok)
            settings = try await app.settings.current()
            #expect(settings.cloudflare == nil)
            #expect(settings.remoteURL == "https://attic.tail1234.ts.net")
            #expect(settings.tailscale?.hostname == "attic")
            #expect(settings.tailscale?.tailnetName == "tail1234.ts.net")
            #expect(try app.identity.open(settings.tailscale?.sealedAuthKey ?? "") == "tskey-auth-secret")
            #expect(settings.shortLinkDomains.map(\.host) == ["go.example.net"])
            #expect(fake.calls.contains("DELETE /zones/z1/dns_records/r1"))
            #expect(fake.calls.contains("DELETE /zones/z1/dns_records/r2"))
            #expect(fake.calls.contains("DELETE /accounts/a1/cfd_tunnel/t1234567"))
            #expect(page["tailnetName"] as? String == "attic.tail1234.ts.net")
            #expect(page["hasTailscaleKey"] as? Bool == true)
            #expect(!page.text.contains("tskey-auth-secret"))
            #expect(page.list("events").contains { ($0["text"] as? String)?.contains("removed attic.example.com") == true })
            #expect(try await admin.get("network").text.contains("removed attic.example.com"))

            // Home only turns it all off, and links go back to the home address.
            #expect(try await self.save(admin, ["remoteMode": "home"]).status == .ok)
            settings = try await app.settings.current()
            #expect(settings.remoteURL == nil)
            #expect(settings.tailscale == nil)
            #expect(settings.cloudflare == nil)
            #expect(settings.publicBaseURL == settings.lanBaseURL)
            #expect(try await self.serverInfo(app).remoteURL == nil)
            #expect(try await admin.get("network").object("status")["title"] as? String == "Home only")
            #expect(try await self.save(admin, ["remoteMode": "nowhere"]).status == .badRequest)
        }
    }

    @Test func aChangeOfCloudflareAddressReplacesTheTunnel() async throws {
        try await withTestApp { app in
            let fake = SetupTests.FakeCloudflare(eventLoop: app.eventLoopGroup.any())
            // The check from outside goes through the app's own client.
            app.clients.use { _ in fake }
            let choice = { (host: String) in RemoteAccess.Choice(mode: .cloudflare, apiToken: "cf-token", publicHostname: host) }
            try await RemoteAccess.apply(choice("attic.example.com"), app: app, client: fake, record: { _ in })
            try await RemoteAccess.apply(choice("files.example.com"), app: app, client: fake, record: { _ in })
            let settings = try await app.settings.current()
            #expect(settings.remoteURL == "https://files.example.com")
            #expect(settings.cloudflare?.hostname == "files.example.com")
            #expect(fake.calls.filter { $0 == "POST /accounts/a1/cfd_tunnel" }.count == 2)
            // The old record and tunnel went before the new ones were made.
            let removed = try #require(fake.calls.firstIndex(of: "DELETE /accounts/a1/cfd_tunnel/t1234567"))
            let created = try #require(fake.calls.lastIndex(of: "POST /accounts/a1/cfd_tunnel"))
            #expect(removed < created)
            #expect(fake.calls.contains("DELETE /zones/z1/dns_records/r1"))
        }
    }

    @Test func aFailedTunnelLeavesAtticHomeOnlyAndSaysWhy() async throws {
        try await withTestApp { app in
            let fake = SetupTests.FakeCloudflare(eventLoop: app.eventLoopGroup.any())
            fake.failOn = "POST /zones/z1/dns_records"
            app.clients.use { _ in fake }
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let failed = try await self.save(admin, ["remoteMode": "cloudflare", "apiToken": "cf-token", "publicHostname": "attic.example.com"])
            #expect(failed.status == .badRequest)
            #expect(failed.reason.contains("Cloudflare: nope"))
            #expect(!failed.text.contains("cf-token"))
            // The page, loaded again, shows how far it got.
            let page = try await admin.get("network")
            #expect(page.text.contains("rollback"))
            #expect(!page.text.contains("cf-token"))
            #expect(page["busy"] as? Bool == false)
            #expect(try await app.settings.current().remoteURL == nil)
            #expect(try await app.settings.current().cloudflare == nil)
        }
    }

    @Test func onlyAdminsReachTheNetworkPage() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley")
            let member = try await AdminWeb.signIn(app, username: "riley", password: "another good password")
            #expect(try await member.get("network").status == .forbidden)
            #expect(try await self.save(member, ["remoteMode": "own-proxy", "remoteProxyURL": "https://files.example.com"]).status == .forbidden)
            #expect(try await member.send(.POST, "network/check").status == .forbidden)
            #expect(try await app.settings.current().remoteURL == nil)

            // Away from home, the console stays closed unless the owner allows it.
            let owner = try await AdminWeb.signIn(app, allowRemote: false)
            try await app.settings.update { $0.remoteAdminAllowed = false }
            #expect(try await owner.get("network").status == .notFound)
            #expect(try await self.save(owner, ["remoteMode": "own-proxy", "remoteProxyURL": "https://files.example.com"]).status == .notFound)
        }
    }

    @Test func theStatusSaysWhetherTheHelperIsUp() {
        var settings = ServerSettings()
        #expect(AdminWebAPIController.networkStatus(settings: settings, helpers: [:]).title == "Home only")
        settings.remoteURL = "https://attic.tail1234.ts.net"
        settings.tailscale = .init(sealedAuthKey: "sealed", hostname: "attic", tailnetName: "tail1234.ts.net")
        #expect(AdminWebAPIController.networkStatus(settings: settings, helpers: ["tailscaled": .running]).ok)
        let down = AdminWebAPIController.networkStatus(settings: settings, helpers: ["tailscaled": .failed])
        #expect(!down.ok)
        #expect(down.detail.contains("failed"))
    }
}
