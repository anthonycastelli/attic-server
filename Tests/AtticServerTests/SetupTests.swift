import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import NIOCore
import Testing
import VaporTesting

struct SetupTests {
    /// Posts a form on a wizard step with the setup cookie.
    func post(_ app: Application, _ step: String, cookie: String, _ form: [String: String]) async throws -> (HTTPStatus, String, String) {
        var result: (HTTPStatus, String, String) = (.ok, "", "")
        var headers = HTTPHeaders()
        headers.add(name: .cookie, value: "\(SetupController.cookieName)=\(cookie)")
        try await app.testing().test(.POST, "setup/\(step)", headers: headers, beforeRequest: { req in
            try req.content.encode(form, as: .urlEncodedForm)
        }, afterResponse: { res in
            result = (res.status, res.headers.first(name: .location) ?? "", res.body.string)
        })
        return result
    }

    @Test func theWizardRunsFromTokenToReady() async throws {
        try await withTestApp { app in
            let token = await app.setupToken.issue()

            // Without the token, every step sends you back to unlock.
            try await app.testing().test(.GET, "setup/storage") { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "/setup/unlock")
            }
            try await app.testing().test(.GET, "setup/unlock") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("Welcome to Attic"), "\(res.body.string.prefix(600))")
                // Until a zone is saved, the page suggests the browser's own.
                #expect(res.body.string.contains("data-suggest-zone"))
                #expect(res.body.string.contains("<option selected>"))
            }
            var cookie = ""
            try await app.testing().test(.POST, "setup/unlock", beforeRequest: { req in
                try req.content.encode(["token": "ATTC-WRONG-WRONG-WRNG", "name": "x"], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.status == .badRequest)
            })
            try await app.testing().test(.POST, "setup/unlock", beforeRequest: { req in
                try req.content.encode(["token": token.lowercased(), "name": "Smith Family Attic", "timeZone": "America/New_York"], as: .urlEncodedForm)
            }, afterResponse: { res in
                #expect(res.headers.first(name: .location) == "/setup/system-check")
                cookie = res.headers.setCookie?[SetupController.cookieName]?.string ?? ""
            })
            #expect(try await app.settings.current().name == "Smith Family Attic")

            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(SetupController.cookieName)=\(cookie)")
            try await app.testing().test(.GET, "setup/system-check", headers: headers) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("File identity"))
            }
            #expect(try await self.post(app, "system-check", cookie: cookie, [:]).1 == "/setup/storage")
            // Without the NAS paths from the compose file, the folders are named as Attic sees them.
            try await app.testing().test(.GET, "setup/storage", headers: headers) { res in
                #expect(res.body.string.contains(app.attic.dataPath))
                #expect(res.body.string.contains(app.attic.systemPath))
            }
            #expect(try await self.post(app, "storage", cookie: cookie, ["quotaGB": "50", "versions": "5", "trashDays": "14"]).1 == "/setup/home-network")
            #expect(try await app.settings.current().defaultQuotaBytes == 50_000_000_000)
            // Network is one step: home and away. A name that isn't a .local name is refused.
            #expect(try await self.post(app, "home-network", cookie: cookie, ["mode": "attic-local", "localName": "nas.example.com", "port": "8443"]).0 == .badRequest)
            // The server's own name is plain HTTP for browsers, so the wizard carries on here.
            #expect(try await self.post(app, "home-network", cookie: cookie, ["mode": "attic-local", "localName": "intersect.local", "port": "8443", "remoteMode": "home"]).1 == "/setup/owner-account")
            #expect(try await app.settings.current().lanURL == "http://intersect.local:8080")
            #expect(try await app.settings.current().httpsPort == 8443)
            #expect(try await app.settings.current().remoteURL == nil)
            // The apps get Caddy's HTTPS address, which they pin.
            let info = try await ServerInfoController.serverInfo(for: app)
            #expect(info.lanURL == URL(string: "http://intersect.local:8080"))
            #expect(info.lanSecureURL == URL(string: "https://intersect.local:8443"))
            try await app.testing().test(.GET, "setup/home-network", headers: headers) { res in
                #expect(!res.body.string.contains("handoff="))
                #expect(res.body.string.contains("http://intersect.local:8080"))
            }

            // The two-factor key comes with a QR code and the key to copy.
            try await app.testing().test(.GET, "setup/owner-account", headers: headers) { res in
                #expect(res.body.string.contains("data:image/svg+xml;base64,"))
                #expect(res.body.string.contains("data-copy="))
            }

            // The owner needs a working two-factor code.
            let secret = TOTP.makeSecret()
            let owner = ["displayName": "Alex Smith", "username": "alex", "password": "correct horse battery", "totpSecret": secret]
            #expect(try await self.post(app, "owner-account", cookie: cookie, owner.merging(["code": "000000"]) { $1 }).0 == .badRequest)
            let code = TOTP.code(secret: secret) ?? ""
            #expect(try await self.post(app, "owner-account", cookie: cookie, owner.merging(["code": code]) { $1 }).1 == "/setup/email")
            let alex = try await UserRecord.query(on: app.db).filter(\.$username == "alex").first()
            #expect(alex?.role == .owner)
            #expect(alex?.totpSecret != nil)

            #expect(try await self.post(app, "email", cookie: cookie, ["skip": "1"]).1 == "/setup/features")
            #expect(try await self.post(app, "features", cookie: cookie, ["links": "on", "linkDays": "14"]).1 == "/setup/invite")
            #expect(try await app.settings.current().mcpEnabled == false)

            let invited = try await self.post(app, "invite", cookie: cookie, ["people": "Jordan Smith, jordan\nRiley Smith, riley"])
            #expect(invited.1 == "/setup/invite")
            try await app.testing().test(.GET, "setup/invite", headers: headers) { res in
                #expect(res.body.string.contains("jordan"))
                #expect(res.body.string.contains("attic://") || res.body.string.contains("invite"))
            }
            try await app.testing().test(.GET, "setup/complete", headers: headers) { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("http://intersect.local:8080"))
            }
            #expect(try await self.post(app, "complete", cookie: cookie, [:]).1 == "/login?next=/server")
            #expect(try await app.settings.current().setupComplete)

            // After setup, the wizard is gone.
            try await app.testing().test(.GET, "setup/unlock") { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "/")
            }
        }
    }

    @Test func aDomainMovesTheWizardToItsHTTPSAddress() async throws {
        try await withTestApp { app in
            let token = await app.setupToken.issue()
            var cookie = ""
            try await app.testing().test(.POST, "setup/unlock", beforeRequest: { req in
                try req.content.encode(["token": token, "name": "Attic"], as: .urlEncodedForm)
            }, afterResponse: { res in
                cookie = res.headers.setCookie?[SetupController.cookieName]?.string ?? ""
            })
            // On plain HTTP the step stays put, to move the wizard to the domain's address.
            #expect(try await self.post(app, "home-network", cookie: cookie, ["mode": "domain", "hostname": "attic.example.com", "port": "8443", "remoteMode": "home"]).1 == "/setup/home-network")
            #expect(try await app.settings.current().lanURL == "https://attic.example.com:8443")
            #expect(try await ServerInfoController.serverInfo(for: app).lanSecureURL == nil)
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(SetupController.cookieName)=\(cookie)")
            var handoff = ""
            try await app.testing().test(.GET, "setup/home-network", headers: headers) { res in
                let page = res.body.string
                #expect(page.contains("HTTPS is on"))
                let marker = "https://attic.example.com:8443/setup/owner-account?handoff="
                if let range = page.range(of: marker) {
                    handoff = String(page[range.upperBound...].prefix { $0 != "\"" })
                }
            }
            #expect(!handoff.isEmpty)
            // The HTTPS address is another origin: the handoff unlocks the wizard there, once.
            var https = HTTPHeaders()
            https.add(name: "X-Forwarded-Proto", value: "https")
            try await app.testing().test(.GET, "setup/owner-account?handoff=\(handoff)", headers: https) { res in
                #expect(res.headers.first(name: .location) == "/setup/owner-account")
                let moved = res.headers.setCookie?[SetupController.cookieName]
                #expect(moved?.string == cookie)
                #expect(moved?.isSecure == true)
            }
            try await app.testing().test(.GET, "setup/owner-account?handoff=\(handoff)", headers: https) { res in
                #expect(res.headers.first(name: .location) == "/setup/unlock")
            }
        }
    }

    @Test func theWizardUsesThePortTheBrowserOpenedItOn() async throws {
        try await withTestApp { app in
            let token = await app.setupToken.issue()
            var cookie = ""
            try await app.testing().test(.POST, "setup/unlock", beforeRequest: { req in
                try req.content.encode(["token": token, "name": "Attic"], as: .urlEncodedForm)
            }, afterResponse: { res in
                cookie = res.headers.setCookie?[SetupController.cookieName]?.string ?? ""
            })
            // Docker published 8080 as 18080.
            var headers = HTTPHeaders()
            headers.add(name: .cookie, value: "\(SetupController.cookieName)=\(cookie)")
            headers.replaceOrAdd(name: .host, value: "192.168.1.20:18080")
            try await app.testing().test(.POST, "setup/home-network", headers: headers, beforeRequest: { req in
                try req.content.encode(["mode": "attic-local", "localName": "intersect.local", "port": "443", "remoteMode": "home"], as: .urlEncodedForm)
            })
            #expect(try await app.settings.current().lanURL == "http://intersect.local:18080")
            #expect(try await ServerInfoController.serverInfo(for: app).lanSecureURL == URL(string: "https://intersect.local"))
        }
    }

    @Test func anHTTPSHomeAddressOnTheServersOwnNameMovesToHTTP() {
        var settings = ServerSettings()
        settings.lanURL = "https://intersect.local:8443"
        settings.httpsPort = 8443
        settings.setupComplete = true
        let moved = settings.moveHomeToHTTP(httpPort: 8080)
        #expect(moved)
        #expect(settings.lanURL == "http://intersect.local:8080")
        #expect(settings.lanSecureURL(httpsPort: 8443) == URL(string: "https://intersect.local:8443"))
        // Once is enough.
        let movedAgain = settings.moveHomeToHTTP(httpPort: 8080)
        #expect(!movedAgain)
        // A domain keeps its HTTPS address, which has a real certificate.
        var domain = ServerSettings()
        domain.homeNetworkMode = .domain
        domain.lanURL = "https://attic.example.com"
        let domainMoved = domain.moveHomeToHTTP(httpPort: 8080)
        #expect(!domainMoved)
        #expect(domain.lanSecureURL(httpsPort: 443) == nil)
    }

    @Test func onlyADomainMovesPagesToHTTPS() {
        var settings = ServerSettings()
        settings.homeNetworkMode = .domain
        settings.lanURL = "https://attic.example.com"
        // Not during setup: HTTPS may not be working yet.
        #expect(HTTPSRedirectMiddleware.target(path: "/browse", query: nil, settings: settings) == nil)
        settings.setupComplete = true
        #expect(HTTPSRedirectMiddleware.target(path: "/browse", query: "sort=name", settings: settings)
            == "https://attic.example.com/browse?sort=name")
        #expect(HTTPSRedirectMiddleware.target(path: "/login", query: nil, settings: settings) == "https://attic.example.com/login")
        // The API answers on both, for health checks and the HTTPS front itself.
        #expect(HTTPSRedirectMiddleware.target(path: "/api/v1/health", query: nil, settings: settings) == nil)
        settings.homeNetworkMode = .ownProxy
        #expect(HTTPSRedirectMiddleware.target(path: "/browse", query: nil, settings: settings) == nil)
        // The server's own name stays on plain HTTP.
        settings.homeNetworkMode = .atticLocal
        settings.lanURL = "http://intersect.local:8080"
        #expect(HTTPSRedirectMiddleware.target(path: "/browse", query: nil, settings: settings) == nil)
    }

    @Test func handoffTicketsWorkOnce() async {
        let token = SetupToken()
        let ticket = await token.issueHandoff(now: Date(timeIntervalSince1970: 0))
        #expect(await !token.takeHandoff(ticket, now: Date(timeIntervalSince1970: SetupToken.handoffLifetime + 1)))
        let fresh = await token.issueHandoff()
        #expect(await token.takeHandoff(fresh))
        #expect(await !token.takeHandoff(fresh))
    }

    @Test func theSetupTokenExpires() async {
        let token = SetupToken()
        let issued = await token.issue(now: Date(timeIntervalSince1970: 0))
        #expect(await token.verify(issued, now: Date(timeIntervalSince1970: 60)))
        #expect(await !token.verify(issued, now: Date(timeIntervalSince1970: SetupToken.lifetime + 1)))
        #expect(SetupToken.generate().hasPrefix("ATTC-"))
        #expect(!SetupToken.generate().contains("0"))
    }

    @Test func theTunnelKeepsTheServerPagesAtHome() throws {
        let ingress = CloudflareAPI.ingress(hostname: "attic.example.com", origin: "http://127.0.0.1:8080")
        let block = try #require(ingress.first)
        let regex = try Regex(block.path ?? "")
        #expect("/server/storage".wholeMatch(of: regex) != nil)
        #expect("/server".wholeMatch(of: regex) != nil)
        // The old address only redirects now, but stays blocked too.
        #expect("/admin/storage".wholeMatch(of: regex) != nil)
        #expect("/servers".wholeMatch(of: regex) == nil)
        #expect("/setup/unlock".wholeMatch(of: regex) != nil)
        #expect("/administrator".wholeMatch(of: regex) == nil)
        #expect("/files/abc".wholeMatch(of: regex) == nil)
        #expect(block.service == "http_status:404")
        #expect(ingress.last?.service == "http_status:404")
    }

    /// Answers Cloudflare API calls from a script, and records them.
    final class FakeCloudflare: Client, @unchecked Sendable {
        let eventLoop: any EventLoop
        var calls: [String] = []
        var failOn: String?

        init(eventLoop: any EventLoop) { self.eventLoop = eventLoop }

        func delegating(to eventLoop: any EventLoop) -> any Client { self }

        func send(_ request: ClientRequest) -> EventLoopFuture<ClientResponse> {
            let path = request.url.path.replacingOccurrences(of: "/client/v4", with: "")
            let call = "\(request.method.rawValue) \(path)"
            self.calls.append(call)
            let result: String
            if let failOn, call.hasPrefix(failOn) {
                return self.eventLoop.makeSucceededFuture(Self.reply(#"{"success":false,"errors":[{"code":1,"message":"nope"}],"result":null}"#))
            }
            switch call {
            case "GET /user/tokens/verify": result = #"{"status":"active"}"#
            case "GET /zones": result = #"[{"id":"z1","name":"example.com","account":{"id":"a1"}}]"#
            case "POST /accounts/a1/cfd_tunnel": result = #"{"id":"t1234567","name":"attic"}"#
            case "GET /accounts/a1/cfd_tunnel/t1234567/token": result = #""connector-token""#
            case "POST /zones/z1/dns_records": result = #"{"id":"r1"}"#
            case "DELETE /accounts/a1/cfd_tunnel/t1234567": result = #"{"id":"t1234567","name":"attic"}"#
            case "DELETE /zones/z1/dns_records/r1": result = #"{"id":"r1"}"#
            default: result = "{}"
            }
            return self.eventLoop.makeSucceededFuture(Self.reply(#"{"success":true,"errors":[],"result":"# + result + "}"))
        }

        static func reply(_ json: String) -> ClientResponse {
            var headers = HTTPHeaders()
            headers.contentType = .json
            return ClientResponse(status: .ok, headers: headers, body: ByteBuffer(string: json))
        }
    }

    @Test func provisioningCreatesTheTunnelAndRecord() async throws {
        try await withTestApp { app in
            let fake = FakeCloudflare(eventLoop: app.eventLoopGroup.any())
            var provisioner = CloudflareProvisioner(app: app, api: CloudflareAPI(token: "cf-token", client: fake))
            let result = try await provisioner.provision(hostname: "attic.example.com")
            #expect(result.tunnelID == "t1234567")
            #expect(result.dnsRecordID == "r1")
            #expect(try app.identity.open(result.sealedTunnelToken ?? "") == "connector-token")
            #expect(fake.calls.contains("PUT /accounts/a1/cfd_tunnel/t1234567/configurations"))
        }
    }

    @Test func aFailedStepRollsBackTheTunnel() async throws {
        try await withTestApp { app in
            let fake = FakeCloudflare(eventLoop: app.eventLoopGroup.any())
            fake.failOn = "POST /zones/z1/dns_records"
            var provisioner = CloudflareProvisioner(app: app, api: CloudflareAPI(token: "cf-token", client: fake))
            await #expect(throws: CloudflareAPI.Failure.self) {
                _ = try await provisioner.provision(hostname: "attic.example.com")
            }
            #expect(fake.calls.contains("DELETE /accounts/a1/cfd_tunnel/t1234567"))
        }
    }

    @Test func theSystemCheckNamesTheNASFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("attic-paths-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let config = AtticConfig(
            dataPath: root + "/data", systemPath: root + "/system", isTesting: true,
            dataHostPath: "/volume1/Attic", systemHostPath: "/volume2/AtticSystem",
        )
        try config.createDirectories()
        #expect(config.dataDisplayPath == "/volume1/Attic")
        #expect(config.systemDisplayPath == "/volume2/AtticSystem")

        let checks = SystemCheck.run(config: config, helpers: [:]).checks
        #expect(checks.first { $0.id == "data" }?.meta == "/volume1/Attic")
        #expect(checks.first { $0.id == "system" }?.meta == "/volume2/AtticSystem")
        #expect(checks.first { $0.id == "system" }?.status == .pass)

        // Without them, the display paths fall back to the container's own.
        let plain = AtticConfig(dataPath: "/data", systemPath: "/system", isTesting: true)
        #expect(plain.dataDisplayPath == "/data")
        #expect(plain.systemDisplayPath == "/system")
    }
}

@Suite struct SetupTimeZoneTests {
    @Test func anUnsavedZoneFollowsTheContainer() {
        let newYork = TimeZone(identifier: "America/New_York")!
        let (zones, selected) = SetupController.timeZones(saved: "UTC", current: newYork)
        #expect(selected == "America/New_York")
        #expect(zones.contains("UTC"))
        #expect(zones == zones.sorted())
    }

    @Test func aSavedZoneStays() {
        let newYork = TimeZone(identifier: "America/New_York")!
        #expect(SetupController.timeZones(saved: "Europe/Paris", current: newYork).selected == "Europe/Paris")
        #expect(SetupController.timeZones(saved: "Not/AZone", current: newYork).selected == "UTC")
    }

    @Test func versionIsDevUnlessTheImageSetsIt() {
        // Tests don't run in the image, which sets ATTIC_VERSION.
        let expected = ProcessInfo.processInfo.environment["ATTIC_VERSION"] ?? "dev"
        #expect(AtticConfig.currentVersion == expected)
    }
}

