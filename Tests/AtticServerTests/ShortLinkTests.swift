import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

struct ShortLinkTests {
    static func domains(_ hosts: String...) -> [ServerSettings.ShortLinkSettings] {
        hosts.map { .init(host: $0) }
    }

    @Test func linksUseASixCharacterCodeOnTheDefaultDomain() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "Taxes 2025.pdf")
            try await app.settings.update { $0.remoteURL = "https://attic.smithfamily.net" }
            let long: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(long.url.absoluteString == "https://attic.smithfamily.net/files/\(long.token)")

            try await app.settings.update { $0.setShortLinkDomains(Self.domains("atc.li", "anth.io")) }
            let short: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            let code = try #require(await ShareLinkRecord.find(short.id, on: app.db)?.shortCode)
            #expect(code.count == 6 && code.allSatisfy { $0.isLetter || $0.isNumber })
            #expect(short.url.absoluteString == "https://atc.li/\(code)")
            #expect(!short.isHomeOnly)
        }
    }

    @Test func eachAccountPicksItsDomainOrTurnsThemOff() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let member = try await TestClient.member(app, username: "sam")
            try await app.settings.update {
                $0.remoteURL = "https://attic.smithfamily.net"
                $0.setShortLinkDomains(Self.domains("atc.li", "anth.io"))
            }
            let mine = try await owner.upload(Data("x".utf8), name: "a.txt")
            let theirs = try await member.upload(Data("y".utf8), name: "b.txt")

            let users = try await UserRecord.query(on: app.db).all()
            let sam = try #require(users.first { $0.username == "sam" })
            sam.shortLinkDomain = "anth.io"
            try await sam.update(on: app.db)
            let samLink: ShareLinkDTO = try await member.send(.POST, Endpoint.itemLinks(theirs.id), body: ShareTests.publicLink, expect: .created)
            #expect(samLink.url.host() == "anth.io")

            let anthony = try #require(users.first { $0.username == "anthony" })
            anthony.shortLinkDomain = ShortLinks.off
            try await anthony.update(on: app.db)
            let myLink: ShareLinkDTO = try await owner.send(.POST, Endpoint.itemLinks(mine.id), body: ShareTests.publicLink, expect: .created)
            #expect(myLink.url.absoluteString == "https://attic.smithfamily.net/files/\(myLink.token)")

            // A pick whose domain the admin removed falls back to the default.
            try await app.settings.update { $0.setShortLinkDomains(Self.domains("atc.li")) }
            let settings = try await app.settings.current()
            #expect(settings.shortLinkBaseURL(choice: "anth.io")?.host() == "atc.li")
            #expect(settings.shortLinkBaseURL(choice: ShortLinks.off) == nil)
            #expect(settings.shortLinkBaseURL(choice: nil)?.host() == "atc.li")
        }
    }

    @Test func theOldSingleDomainStillLoads() throws {
        // Settings saved before there could be several short domains.
        var old = ServerSettings()
        old.shortLinks = .init(host: "atc.li")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        object.removeValue(forKey: "shortDomains")
        let json = try JSONSerialization.data(withJSONObject: object)
        var settings = try JSONDecoder().decode(ServerSettings.self, from: json)
        #expect(settings.shortLinkDomains.map(\.host) == ["atc.li"])
        settings.setShortLinkDomains(Self.domains("atc.li", "anth.io"))
        #expect(settings.shortLinks == nil)
        #expect(settings.shortLinkDomains.map(\.host) == ["atc.li", "anth.io"])
    }

    @Test func everyShortDomainResolvesCodesAndOldTokens() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            try await app.settings.update {
                $0.remoteURL = "https://attic.smithfamily.net"
                $0.setShortLinkDomains(Self.domains("atc.li", "anth.io"))
            }
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            let code = String(link.url.path().dropFirst())
            for host in ["ATC.li", "anth.io"] {
                try await app.testing().test(.GET, code, headers: ["Host": host]) { res in
                    #expect(res.status == .seeOther)
                    #expect(res.headers.first(name: .location) == "https://attic.smithfamily.net/files/\(link.token)")
                    #expect(res.headers.first(name: .cacheControl) == "no-store")
                }
            }
            // Short links handed out before codes carried the whole token.
            try await app.testing().test(.GET, "gBD64P1xllJr88WKwdOv2l", headers: ["Host": "atc.li"]) { res in
                #expect(res.headers.first(name: .location) == "https://attic.smithfamily.net/files/gBD64P1xllJr88WKwdOv2l")
            }
            try await app.testing().test(.GET, "", headers: ["Host": "atc.li"]) { res in
                #expect(res.headers.first(name: .location) == "https://attic.smithfamily.net")
            }
            for path in ["server", "login", "browse", "files/\(link.token)", "api/v1/me", "attic.css", "../etc/passwd", "abc12"] {
                try await app.testing().test(.GET, path, headers: ["Host": "atc.li"]) { res in
                    #expect(res.status == .notFound, "\(path)")
                }
            }
            try await app.testing().test(.POST, code, headers: ["Host": "atc.li"]) { res in
                #expect(res.status == .notFound)
            }
            try await app.testing().test(.GET, "login", headers: ["Host": "attic.smithfamily.net"]) { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func guessingCodesIsRateLimited() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            try await app.settings.update {
                $0.remoteURL = "https://attic.smithfamily.net"
                $0.setShortLinkDomains(Self.domains("atc.li"))
            }
            for _ in 0..<30 {
                try await app.testing().test(.GET, "zzzzzz", headers: ["Host": "atc.li"]) { res in
                    #expect(res.status == .notFound)
                }
            }
            try await app.testing().test(.GET, "zzzzzy", headers: ["Host": "atc.li"]) { res in
                #expect(res.status == .tooManyRequests)
            }
        }
    }

    @Test func oldLinksGetCodesWhenTheServerUpdates() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            let record = try #require(try await ShareLinkRecord.find(link.id, on: app.db))
            record.shortCode = nil
            try await record.update(on: app.db)
            try await ShortLinks.assignMissingCodes(on: app.db)
            #expect(try await ShareLinkRecord.find(link.id, on: app.db)?.shortCode?.count == 6)
        }
    }

    @Test func hostsAreCleanedUp() {
        #expect(ShortLinks.normalizedHost("https://ATC.li/") == "atc.li")
        #expect(ShortLinks.normalizedHost(" go.smithfamily.net. ") == "go.smithfamily.net")
        #expect(ShortLinks.normalizedHost("atc") == nil)
        #expect(ShortLinks.normalizedHost("bad host.com") == nil)
        #expect(ShortLinks.normalizedHost("-x.com") == nil)
    }

    @Test func theTunnelPassesOnlyCodesOnEachShortDomain() throws {
        let rules = CloudflareAPI.ingress(hostname: "attic.smithfamily.net", origin: "http://127.0.0.1:8080", shortHosts: ["atc.li", "anth.io"])
        #expect(rules.map(\.hostname) == ["attic.smithfamily.net", "attic.smithfamily.net", "atc.li", "atc.li", "anth.io", "anth.io", nil])
        #expect(rules[2].path == ShortLinks.pathPattern && rules[2].service == "http://127.0.0.1:8080")
        #expect(rules[3].service == "http_status:404")
        let pattern = try Regex(ShortLinks.pathPattern)
        #expect("/abc123".wholeMatch(of: pattern) != nil)
        #expect("/gBD64P1xllJr88WKwdOv2l".wholeMatch(of: pattern) != nil)
        #expect("/".wholeMatch(of: pattern) != nil)
        #expect("/abc12".wholeMatch(of: pattern) == nil)
        #expect("/admin/x".wholeMatch(of: pattern) == nil)
    }

    @Test func adminsAddRemoveAndReorderDomains() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let web = WebTests()
            let cookie = try await web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            try await app.testing().test(.GET, "server/links", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("Set up remote access first"))
            }
            try await app.settings.update { $0.remoteURL = "https://attic.smithfamily.net" }
            func post(_ form: [String: String]) async throws -> String? {
                var location: String?
                try await app.testing().test(.POST, "server/short-links", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                    try req.content.encode(form, as: .urlEncodedForm)
                }) { res in location = res.headers.first(name: .location) }
                return location
            }
            #expect(try await post(["action": "add", "host": "https://Go.SmithFamily.net/"]) == "/server/links?saved=1")
            #expect(try await post(["action": "add", "host": "anth.io"]) == "/server/links?saved=1")
            #expect(try await post(["action": "add", "host": "anth.io"])?.contains("error=") == true)
            #expect(try await post(["action": "add", "host": "attic.smithfamily.net"])?.contains("error=") == true)
            #expect(try await app.settings.current().shortLinkDomains.map(\.host) == ["go.smithfamily.net", "anth.io"])
            try await app.testing().test(.GET, "server/links", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("https://anth.io/abc123"))
                #expect(res.body.string.contains("Make Default"))
            }

            _ = try await post(["action": "default", "host": "anth.io"])
            #expect(try await app.settings.current().shortLinkDomains.map(\.host) == ["anth.io", "go.smithfamily.net"])
            _ = try await post(["action": "remove", "host": "anth.io"])
            #expect(try await app.settings.current().shortLinkDomains.map(\.host) == ["go.smithfamily.net"])
        }
    }

    @Test func peoplePickTheirDomainOnTheAccountPage() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let web = WebTests()
            let cookie = web.cookieHeaders(try await web.signIn(app))
            #expect((try await WebJSON.get(app, "api/v1/web/account", headers: cookie)["shortLinks"] as? [Any])?.isEmpty == true)
            try await app.settings.update {
                $0.remoteURL = "https://attic.smithfamily.net"
                $0.setShortLinkDomains(Self.domains("atc.li", "anth.io"))
            }
            let options = try await WebJSON.get(app, "api/v1/web/account", headers: cookie)["shortLinks"] as? [[String: Any]] ?? []
            #expect(options.map { $0["value"] as? String } == ["atc.li", "anth.io", ShortLinks.off])
            #expect(options.first?["title"] as? String == "atc.li (the server's default)")
            #expect(options.first?["selected"] as? Bool == true)
            for (choice, expected) in [("anth.io", "anth.io"), (ShortLinks.off, ShortLinks.off)] {
                let saved = try await WebJSON.send(app, .PUT, "api/v1/web/account/short-link", headers: cookie, body: ["choice": choice])
                #expect(saved.status == .noContent)
                #expect(try await UserRecord.query(on: app.db).filter(\.$username == "anthony").first()?.shortLinkDomain == expected)
            }
            let evil = try await WebJSON.send(app, .PUT, "api/v1/web/account/short-link", headers: cookie, body: ["choice": "evil.example"])
            #expect(evil.status == .badRequest)
            // Only Attic's own pages can change it.
            let forged = try await WebJSON.send(app, .PUT, "api/v1/web/account/short-link", headers: cookie, body: ["choice": "anth.io"],
                                                webHeader: false)
            #expect(forged.status == .unauthorized)
        }
    }
}
