import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import NIOCore
import Testing
import VaporTesting

struct SetupTests {
    /// One answer from the wizard's API: the status, the JSON, the raw body and the setup cookie it set.
    struct Answer {
        var status: HTTPStatus
        var json: [String: Any]
        var body: String
        var cookie: HTTPCookies.Value?

        var next: String { self.json["next"] as? String ?? "" }
        var reason: String { self.json["reason"] as? String ?? "" }
        subscript(_ key: String) -> [String: Any] { self.json[key] as? [String: Any] ?? [:] }
    }

    /// Calls `/api/v1/web/setup/<path>` the way the web app does: JSON, with `X-Attic-Web`
    /// unless `webHeader` is false, and the setup cookie when there is one.
    static func call(
        _ app: Application, _ method: HTTPMethod, _ path: String, cookie: String? = nil, body: [String: Any]? = nil,
        headers extra: HTTPHeaders = [:], webHeader: Bool = true,
    ) async throws -> Answer {
        var headers = extra
        if webHeader { headers.add(name: "X-Attic-Web", value: "1") }
        if let cookie { headers.add(name: .cookie, value: "\(SetupController.cookieName)=\(cookie)") }
        var answer = Answer(status: .ok, json: [:], body: "")
        try await app.testing().test(method, "api/v1/web/setup/\(path)", headers: headers, beforeRequest: { req in
            if let body {
                req.headers.contentType = .json
                req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: body))
            }
        }, afterResponse: { res in
            answer = Answer(
                status: res.status,
                json: (try? JSONSerialization.jsonObject(with: Data(buffer: res.body))) as? [String: Any] ?? [:],
                body: res.body.string,
                cookie: res.headers.setCookie?[SetupController.cookieName],
            )
        })
        return answer
    }

    /// Saves a wizard step with the setup cookie: the status, where to go next, and the body.
    func post(_ app: Application, _ step: String, cookie: String, _ body: [String: Any]) async throws -> (HTTPStatus, String, String) {
        let answer = try await Self.call(app, .POST, step, cookie: cookie, body: body)
        return (answer.status, answer.next, answer.body)
    }

    /// Unlocks the wizard and returns the setup cookie.
    static func unlock(_ app: Application, _ extra: [String: Any] = [:]) async throws -> String {
        let token = await app.setupToken.issue()
        let answer = try await self.call(app, .POST, "unlock", body: ["token": token, "name": "Attic"].merging(extra) { $1 })
        #expect(answer.status == .ok, "\(answer.body)")
        return answer.cookie?.string ?? ""
    }

    @Test func theWizardRunsFromTokenToReady() async throws {
        try await withTestApp { app in
            let token = await app.setupToken.issue()

            // Without the token, every step but unlock is refused, and so is the backup.
            let locked = try await Self.call(app, .GET, "storage")
            #expect(locked.status == .unauthorized)
            #expect(try await Self.call(app, .POST, "storage", body: ["quotaGB": "1"]).status == .unauthorized)
            #expect(try await Self.call(app, .GET, "restore").status == .unauthorized)
            try await app.testing().test(.GET, "setup/settings.json") { res in
                #expect(res.status == .unauthorized)
            }
            let unlockPage = try await Self.call(app, .GET, "unlock")
            #expect(unlockPage.status == .ok)
            #expect(unlockPage.json["heading"] as? String == "Welcome to Attic")
            #expect(unlockPage.json["total"] as? Int == SetupController.steps.count)
            // Until a zone is saved, the page suggests the browser's own.
            #expect(unlockPage["unlock"]["suggestsZone"] as? Bool == true)
            #expect((unlockPage["unlock"]["timeZones"] as? [String])?.contains("UTC") == true)

            let wrong = try await Self.call(app, .POST, "unlock", body: ["token": "ATTC-WRONG-WRONG-WRNG", "name": "x"])
            #expect(wrong.status == .unauthorized)
            #expect(wrong.cookie == nil)
            // A change without X-Attic-Web is refused, even with the right token.
            let noHeader = try await Self.call(app, .POST, "unlock", body: ["token": token, "name": "x"], webHeader: false)
            #expect(noHeader.status == .forbidden)

            let unlocked = try await Self.call(app, .POST, "unlock", body: ["token": token.lowercased(), "name": "Smith Family Attic", "timeZone": "America/New_York"])
            #expect(unlocked.next == "/setup/system-check")
            #expect(unlocked.cookie?.isHTTPOnly == true)
            let cookie = unlocked.cookie?.string ?? ""
            #expect(!cookie.isEmpty)
            #expect(!unlocked.body.contains(token))
            #expect(try await app.settings.current().name == "Smith Family Attic")
            // A made-up cookie doesn't unlock anything.
            #expect(try await Self.call(app, .GET, "storage", cookie: "forged").status == .unauthorized)

            let check = try await Self.call(app, .GET, "system-check", cookie: cookie)
            #expect(check.status == .ok)
            #expect(check.body.contains("File identity"))
            #expect(try await self.post(app, "system-check", cookie: cookie, [:]).1 == "/setup/storage")
            // Without the NAS paths from the compose file, the folders are named as Attic sees them.
            let storage = try await Self.call(app, .GET, "storage", cookie: cookie)
            let folders = (storage["storage"]["folders"] as? [[String: Any]] ?? []).map { $0["path"] as? String }
            #expect(folders == [app.attic.dataPath, app.attic.systemPath])
            #expect(try await self.post(app, "storage", cookie: cookie, ["quotaGB": "50", "versions": 5, "trashDays": 14]).1 == "/setup/home-network")
            #expect(try await app.settings.current().defaultQuotaBytes == 50_000_000_000)
            #expect(try await app.settings.current().versionsToKeep == 5)
            // Network is one step: home and away. A name that isn't a .local name is refused.
            let badName = try await self.post(app, "home-network", cookie: cookie, ["mode": "attic-local", "localName": "nas.example.com", "port": 8443])
            #expect(badName.0 == .badRequest)
            #expect(badName.2.contains("ending in .local"))
            // The server's own name is plain HTTP for browsers, so the wizard carries on here.
            #expect(try await self.post(app, "home-network", cookie: cookie, ["mode": "attic-local", "localName": "intersect.local", "port": 8443, "remoteMode": "home"]).1 == "/setup/owner-account")
            #expect(try await app.settings.current().lanURL == "http://intersect.local:8080")
            #expect(try await app.settings.current().httpsPort == 8443)
            #expect(try await app.settings.current().remoteURL == nil)
            // The apps get Caddy's HTTPS address, which they pin.
            let info = try await ServerInfoController.serverInfo(for: app)
            #expect(info.lanURL == URL(string: "http://intersect.local:8080"))
            #expect(info.lanSecureURL == URL(string: "https://intersect.local:8443"))
            let network = try await Self.call(app, .GET, "home-network", cookie: cookie)
            #expect(network["network"]["httpsHandoff"] == nil)
            #expect(network["network"]["homeHTTPAddress"] as? String == "http://intersect.local:8080")
            #expect(network["network"]["localName"] as? String == "intersect.local")

            // The two-factor key comes with a QR code and the key to copy.
            let ownerPage = try await Self.call(app, .GET, "owner-account", cookie: cookie)
            #expect((ownerPage["owner"]["totpQR"] as? String)?.hasPrefix("data:image/svg+xml;base64,") == true)
            #expect(ownerPage["owner"]["totpSecret"] is String)
            #expect(ownerPage["owner"]["ownerExists"] as? Bool == false)

            // The owner needs a working two-factor code; a refusal doesn't send the password back.
            let secret = TOTP.makeSecret()
            let owner = ["displayName": "Alex Smith", "username": "alex", "password": "correct horse battery", "totpSecret": secret]
            let badCode = try await self.post(app, "owner-account", cookie: cookie, owner.merging(["code": "000000"]) { $1 })
            #expect(badCode.0 == .badRequest)
            #expect(!badCode.2.contains("correct horse battery"))
            let code = TOTP.code(secret: secret) ?? ""
            #expect(try await self.post(app, "owner-account", cookie: cookie, owner.merging(["code": code]) { $1 }).1 == "/setup/email")
            let alex = try await UserRecord.query(on: app.db).filter(\.$username == "alex").first()
            #expect(alex?.role == .owner)
            #expect(alex?.totpSecret != nil)
            // Once there's an owner, the page has no new key to show.
            let ownerDone = try await Self.call(app, .GET, "owner-account", cookie: cookie)
            #expect(ownerDone["owner"]["ownerExists"] as? Bool == true)
            #expect(ownerDone["owner"]["totpSecret"] == nil)

            // Going back shows what's saved, so saving again doesn't take the tunnel down.
            _ = try await app.settings.update {
                $0.cloudflare = .init(
                    sealedToken: "", accountID: "a", zoneID: "z", zoneName: "example.com", hostname: "attic.example.com",
                    tunnelID: "t", tunnelName: "attic", tunnelCreatedByAttic: true,
                )
                $0.remoteURL = "https://attic.example.com"
                $0.defaultQuotaBytes = nil
            }
            let networkAgain = try await Self.call(app, .GET, "home-network", cookie: cookie)
            #expect(networkAgain["network"]["remoteMode"] as? String == "cloudflare")
            #expect(networkAgain["network"]["remoteHost"] as? String == "attic.example.com")
            let storageAgain = try await Self.call(app, .GET, "storage", cookie: cookie)
            #expect(storageAgain["storage"]["quotaGB"] as? String == "")
            _ = try await app.settings.update { $0.cloudflare = nil; $0.remoteURL = nil }

            // Email: a mail server without a from address is refused, and the password isn't sent back.
            let badMail = try await self.post(app, "email", cookie: cookie, ["smtpHost": "smtp.example.com", "smtpPassword": "mail-secret-123", "smtpFrom": "nope"])
            #expect(badMail.0 == .badRequest)
            #expect(!badMail.2.contains("mail-secret-123"))
            #expect(try await self.post(app, "email", cookie: cookie, ["smtpHost": "smtp.example.com", "smtpPassword": "mail-secret-123", "smtpFrom": "attic@example.com"]).1 == "/setup/features")
            #expect(try await app.settings.current().smtp?.sealedPassword != "mail-secret-123")
            #expect(try await self.post(app, "email", cookie: cookie, ["skip": true]).1 == "/setup/features")
            #expect(try await app.settings.current().smtp == nil)
            #expect(try await self.post(app, "features", cookie: cookie, ["links": true, "linkDays": 14]).1 == "/setup/invite")
            #expect(try await app.settings.current().mcpEnabled == false)
            #expect(try await app.settings.current().publicLinksEnabled)
            #expect(try await Self.call(app, .GET, "features", cookie: cookie)["features"]["linkDays"] as? Int == 14)

            let invited = try await self.post(app, "invite", cookie: cookie, ["people": "Jordan Smith, jordan\nRiley Smith, riley"])
            #expect(invited.1 == "/setup/invite")
            let invites = try await Self.call(app, .GET, "invite", cookie: cookie)["invite"]["invites"] as? [[String: Any]] ?? []
            #expect(invites.map { $0["username"] as? String } == ["jordan", "riley"])
            #expect((invites.first?["link"] as? String)?.isEmpty == false)

            // Every step so far is ticked in the rail.
            let complete = try await Self.call(app, .GET, "complete", cookie: cookie)
            #expect(complete.status == .ok)
            let endpoints = complete["complete"]["endpoints"] as? [[String: Any]] ?? []
            #expect(endpoints.first?["value"] as? String == "http://intersect.local:8080")
            let rail = complete.json["steps"] as? [[String: Any]] ?? []
            #expect(rail.map { $0["state"] as? String } == ["done", "done", "done", "done", "done", "done", "done", "done", "current"])

            // The settings backup is a file, with secrets still sealed.
            var cookieHeaders = HTTPHeaders()
            cookieHeaders.add(name: .cookie, value: "\(SetupController.cookieName)=\(cookie)")
            try await app.testing().test(.GET, "setup/settings.json", headers: cookieHeaders) { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .contentDisposition)?.contains("attic-settings.json") == true)
                #expect(res.body.string.contains("Smith Family Attic"))
            }

            let done = try await Self.call(app, .POST, "complete", cookie: cookie)
            #expect(done.next == "/login?next=/server")
            #expect(done.cookie?.string == "")
            #expect(try await app.settings.current().setupComplete)

            // After setup, the wizard is gone.
            #expect(try await Self.call(app, .GET, "unlock").status == .gone)
            #expect(try await Self.call(app, .GET, "storage", cookie: cookie).status == .gone)
            #expect(try await Self.call(app, .POST, "unlock", body: ["token": token]).status == .gone)
        }
    }

    @Test func unknownStepsAreNotFound() async throws {
        try await withTestApp { app in
            let cookie = try await Self.unlock(app)
            #expect(try await Self.call(app, .GET, "nowhere", cookie: cookie).status == .notFound)
            #expect(try await Self.call(app, .POST, "nowhere", cookie: cookie, body: [:]).status == .notFound)
        }
    }

    @Test func aDomainMovesTheWizardToItsHTTPSAddress() async throws {
        try await withTestApp { app in
            let cookie = try await Self.unlock(app)
            // On plain HTTP the step stays put, to move the wizard to the domain's address.
            #expect(try await self.post(app, "home-network", cookie: cookie, ["mode": "domain", "hostname": "attic.example.com", "port": 8443, "remoteMode": "home"]).1 == "/setup/home-network")
            #expect(try await app.settings.current().lanURL == "https://attic.example.com:8443")
            #expect(try await ServerInfoController.serverInfo(for: app).lanSecureURL == nil)
            let page = try await Self.call(app, .GET, "home-network", cookie: cookie)
            #expect(page["network"]["httpsAddress"] as? String == "https://attic.example.com:8443")
            let link = page["network"]["httpsHandoff"] as? String ?? ""
            let marker = "https://attic.example.com:8443/setup/owner-account?handoff="
            #expect(link.hasPrefix(marker))
            let handoff = String(link.dropFirst(marker.count))
            #expect(!handoff.isEmpty)
            // The HTTPS address is another origin: the handoff unlocks the wizard there, once.
            var https = HTTPHeaders()
            https.add(name: "X-Forwarded-Proto", value: "https")
            let moved = try await Self.call(app, .POST, "handoff", body: ["ticket": handoff], headers: https)
            #expect(moved.status == .noContent)
            #expect(moved.cookie?.string == cookie)
            #expect(moved.cookie?.isSecure == true)
            #expect(try await Self.call(app, .GET, "owner-account", cookie: moved.cookie?.string, headers: https).status == .ok)
            #expect(try await Self.call(app, .POST, "handoff", body: ["ticket": handoff], headers: https).status == .unauthorized)
            #expect(try await Self.call(app, .POST, "handoff", body: ["ticket": "made-up"], headers: https).status == .unauthorized)
        }
    }

    @Test func theWizardUsesThePortTheBrowserOpenedItOn() async throws {
        try await withTestApp { app in
            let cookie = try await Self.unlock(app)
            // Docker published 8080 as 18080.
            var headers = HTTPHeaders()
            headers.replaceOrAdd(name: .host, value: "192.168.1.20:18080")
            let saved = try await Self.call(app, .POST, "home-network", cookie: cookie,
                                            body: ["mode": "attic-local", "localName": "intersect.local", "port": 443, "remoteMode": "home"], headers: headers)
            #expect(saved.status == .ok)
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

    @Test func theTunnelOpensEverythingButSetup() throws {
        let ingress = CloudflareAPI.ingress(hostname: "attic.example.com", origin: "http://127.0.0.1:8080")
        let block = try #require(ingress.first)
        let regex = try Regex(block.path ?? "")
        for path in ["/", "/server", "/server/storage", "/admin/storage", "/server/move/file", "/api/v1/web/admin/people"] {
            #expect(path.wholeMatch(of: regex) == nil, "\(path)")
        }
        #expect("/setup".wholeMatch(of: regex) != nil)
        #expect("/setup/unlock".wholeMatch(of: regex) != nil)
        #expect("/api/v1/web/setup/unlock".wholeMatch(of: regex) != nil)
        #expect("/api/v1/web/session".wholeMatch(of: regex) == nil)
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

    @Test func anOlderTunnelGetsTheNewRulesOnce() async throws {
        try await withTestApp { app in
            let fake = FakeCloudflare(eventLoop: app.eventLoopGroup.any())
            var provisioner = CloudflareProvisioner(app: app, api: CloudflareAPI(token: "cf-token", client: fake))
            var old = try await provisioner.provision(hostname: "attic.example.com")
            old.ingressVersion = 2
            try await app.settings.update { [old] in $0.cloudflare = old }
            let update = "PUT /accounts/a1/cfd_tunnel/t1234567/configurations"
            fake.calls = []
            // A failure says so and leaves it to try again.
            fake.failOn = update
            #expect(await CloudflareAPI.updateTunnelRules(app: app, client: fake)?.ok == false)
            #expect(try await app.settings.current().cloudflare?.ingressVersion == 2)
            fake.failOn = nil
            // Check Again updates them too.
            #expect(await RemoteAccess.checkCloudflare(app: app, client: fake).contains { $0.area == "ingress" && $0.ok })
            #expect(try await app.settings.current().cloudflare?.ingressVersion == CloudflareAPI.ingressVersion)
            #expect(await CloudflareAPI.updateTunnelRules(app: app, client: fake) == nil)
            #expect(fake.calls.filter { $0 == update }.count == 2)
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

