import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

/// Admin › Network: every away-from-home choice from setup can be made, changed or
/// removed afterwards, and nothing secret comes back on the page.
struct AdminNetworkTests {
    func signIn(_ app: Application, username: String, password: String) async throws -> String {
        var cookie = ""
        try await app.testing().test(.POST, "login", beforeRequest: { req in
            try req.content.encode(["username": username, "password": password, "next": "/browse", "remember": "on"], as: .urlEncodedForm)
        }, afterResponse: { res in
            cookie = res.headers.setCookie?[AuthenticateMiddleware.sessionCookie]?.string ?? ""
        })
        return cookie
    }

    /// Posts the form and returns the status, the redirect and the page.
    func post(_ app: Application, _ path: String, cookie: String, _ form: [String: String]) async throws -> (HTTPStatus, String?, String) {
        var result: (HTTPStatus, String?, String) = (.ok, nil, "")
        try await app.testing().test(.POST, path, headers: WebTests().cookieHeaders(cookie), beforeRequest: { req in
            try req.content.encode(form, as: .urlEncodedForm)
        }) { res in result = (res.status, res.headers.first(name: .location), res.body.string) }
        return result
    }

    func page(_ app: Application, cookie: String) async throws -> String {
        var body = ""
        try await app.testing().test(.GET, "server/network", headers: WebTests().cookieHeaders(cookie)) { res in
            #expect(res.status == .ok)
            body = res.body.string
        }
        return body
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
            let cookie = try await self.signIn(app, username: "anthony", password: "correct horse battery")
            try await app.settings.update {
                $0.remoteAdminAllowed = true
                $0.lanURL = "http://intersect.local:8080"
                $0.setupComplete = true
            }
            var body = try await self.page(app, cookie: cookie)
            #expect(body.contains("Home only"))
            #expect(body.contains("http://intersect.local:8080"))

            // Own proxy: only an HTTPS address.
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "own-proxy", "remoteProxyURL": "http://files.example.com"]).0 == .badRequest)
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "own-proxy", "remoteProxyURL": "https://files.example.com"]).1 == "/server/network?saved=1")
            #expect(try await app.settings.current().publicBaseURL?.host() == "files.example.com")
            #expect(try await self.serverInfo(app).remoteURL?.absoluteString == "https://files.example.com")

            // Cloudflare: a tunnel and a record, with the token sealed and never shown.
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "cloudflare", "apiToken": "cf-token", "publicHostname": "Attic.Example.com"]).1 == "/server/network?saved=1")
            var settings = try await app.settings.current()
            let cloudflare = try #require(settings.cloudflare)
            #expect(settings.remoteURL == "https://attic.example.com")
            #expect(cloudflare.sealedToken != "cf-token")
            #expect(try app.identity.open(cloudflare.sealedToken) == "cf-token")
            #expect(fake.calls.filter { $0 == "POST /accounts/a1/cfd_tunnel" }.count == 1)
            #expect(try await self.serverInfo(app).remoteURL?.absoluteString == "https://attic.example.com")
            body = try await self.page(app, cookie: cookie)
            #expect(body.contains("attic.example.com"))
            #expect(body.contains("Saved. Leave blank to keep it."))
            #expect(!body.contains("cf-token"))
            #expect(!body.contains("connector-token"))
            #expect(body.contains("tunnel"))

            // The same address with a new token keeps the tunnel and replaces the token.
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "cloudflare", "apiToken": "cf-token-2", "publicHostname": "attic.example.com"]).1 == "/server/network?saved=1")
            settings = try await app.settings.current()
            #expect(try app.identity.open(settings.cloudflare?.sealedToken ?? "") == "cf-token-2")
            #expect(settings.cloudflare?.tunnelID == cloudflare.tunnelID)
            // Blank keeps it too.
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "cloudflare", "publicHostname": "attic.example.com"]).1 == "/server/network?saved=1")
            #expect(try app.identity.open(try await app.settings.current().cloudflare?.sealedToken ?? "") == "cf-token-2")
            #expect(fake.calls.filter { $0 == "POST /accounts/a1/cfd_tunnel" }.count == 1)
            #expect(!fake.calls.contains("DELETE /accounts/a1/cfd_tunnel/t1234567"))

            // A short domain Attic added in Cloudflare goes with the tunnel; others stay.
            try await app.settings.update {
                $0.setShortLinkDomains([.init(host: "atc.li", zoneID: "z1", dnsRecordID: "r2"), .init(host: "go.example.net")])
            }

            // Switching to Tailscale removes the tunnel and its records first.
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "tailscale", "authKey": "nope", "tailnetName": "attic.tail1234.ts.net"]).0 == .badRequest)
            #expect(try await app.settings.current().cloudflare != nil)
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "tailscale", "authKey": "tskey-auth-secret", "tailnetName": "attic.tail1234.ts.net"]).1 == "/server/network?saved=1")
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
            body = try await self.page(app, cookie: cookie)
            #expect(body.contains("attic.tail1234.ts.net"))
            #expect(!body.contains("tskey-auth-secret"))
            #expect(body.contains("removed attic.example.com"))

            // Home only turns it all off, and links go back to the home address.
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "home"]).1 == "/server/network?saved=1")
            settings = try await app.settings.current()
            #expect(settings.remoteURL == nil)
            #expect(settings.tailscale == nil)
            #expect(settings.cloudflare == nil)
            #expect(settings.publicBaseURL == settings.lanBaseURL)
            #expect(try await self.serverInfo(app).remoteURL == nil)
            #expect(try await self.page(app, cookie: cookie).contains("Home only"))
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
            let cookie = try await self.signIn(app, username: "anthony", password: "correct horse battery")
            try await app.settings.update { $0.remoteAdminAllowed = true }
            let (status, _, body) = try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "cloudflare", "apiToken": "cf-token", "publicHostname": "attic.example.com"])
            #expect(status == .badRequest)
            #expect(body.contains("Cloudflare: nope"))
            #expect(body.contains("rollback"))
            #expect(!body.contains("cf-token"))
            #expect(try await app.settings.current().remoteURL == nil)
            #expect(try await app.settings.current().cloudflare == nil)
        }
    }

    @Test func onlyAdminsReachTheNetworkPage() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley")
            try await app.settings.update { $0.remoteAdminAllowed = true }
            let cookie = try await self.signIn(app, username: "riley", password: "another good password")
            try await app.testing().test(.GET, "server/network", headers: WebTests().cookieHeaders(cookie)) { res in
                #expect(res.status == .forbidden)
            }
            #expect(try await self.post(app, "server/network", cookie: cookie, ["remoteMode": "own-proxy", "remoteProxyURL": "https://files.example.com"]).0 == .forbidden)
            #expect(try await app.settings.current().remoteURL == nil)

            // Away from home, the console stays closed unless the owner allows it.
            try await app.settings.update { $0.remoteAdminAllowed = false }
            let owner = try await self.signIn(app, username: "anthony", password: "correct horse battery")
            try await app.testing().test(.GET, "server/network", headers: WebTests().cookieHeaders(owner)) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test func theStatusSaysWhetherTheHelperIsUp() {
        var settings = ServerSettings()
        #expect(AdminWebController.networkStatus(settings: settings, helpers: [:]).title == "Home only")
        settings.remoteURL = "https://attic.tail1234.ts.net"
        settings.tailscale = .init(sealedAuthKey: "sealed", hostname: "attic", tailnetName: "tail1234.ts.net")
        #expect(AdminWebController.networkStatus(settings: settings, helpers: ["tailscaled": .running]).ok)
        let down = AdminWebController.networkStatus(settings: settings, helpers: ["tailscaled": .failed])
        #expect(!down.ok)
        #expect(down.detail.contains("failed"))
    }
}
