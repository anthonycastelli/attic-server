import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

struct ShortLinkTests {
    @Test func linksUseTheShortDomainOnceItIsSetUp() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "Taxes 2025.pdf")
            try await app.settings.update { $0.remoteURL = "https://attic.smithfamily.net" }
            let long: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(long.url.absoluteString == "https://attic.smithfamily.net/files/\(long.token)")

            try await app.settings.update { $0.shortLinks = .init(host: "atc.li") }
            let short: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(short.url.absoluteString == "https://atc.li/\(short.token)")
            #expect(!short.isHomeOnly)
        }
    }

    @Test func theShortDomainOnlyRedirectsLinks() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            try await app.settings.update {
                $0.remoteURL = "https://attic.smithfamily.net"
                $0.shortLinks = .init(host: "atc.li")
            }
            let short: HTTPHeaders = ["Host": "ATC.li"]
            try await app.testing().test(.GET, "gBD64P1xllJr88WKwdOv2l", headers: short) { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location) == "https://attic.smithfamily.net/files/gBD64P1xllJr88WKwdOv2l")
                #expect(res.headers.first(name: .cacheControl) == "no-store")
            }
            try await app.testing().test(.GET, "", headers: short) { res in
                #expect(res.headers.first(name: .location) == "https://attic.smithfamily.net")
            }
            for path in ["admin", "login", "browse", "files/gBD64P1xllJr88WKwdOv2l", "api/v1/me", "attic.css", "../etc/passwd"] {
                try await app.testing().test(.GET, path, headers: short) { res in
                    #expect(res.status == .notFound, "\(path)")
                }
            }
            try await app.testing().test(.POST, "gBD64P1xllJr88WKwdOv2l", headers: short) { res in
                #expect(res.status == .notFound)
            }
            // The main address is unchanged.
            try await app.testing().test(.GET, "login", headers: ["Host": "attic.smithfamily.net"]) { res in
                #expect(res.status == .ok)
            }
        }
    }

    @Test func hostsAreCleanedUp() {
        #expect(ShortLinks.normalizedHost("https://ATC.li/") == "atc.li")
        #expect(ShortLinks.normalizedHost(" go.smithfamily.net. ") == "go.smithfamily.net")
        #expect(ShortLinks.normalizedHost("atc") == nil)
        #expect(ShortLinks.normalizedHost("bad host.com") == nil)
        #expect(ShortLinks.normalizedHost("-x.com") == nil)
    }

    @Test func theTunnelPassesOnlyTokensOnTheShortDomain() throws {
        let rules = CloudflareAPI.ingress(hostname: "attic.smithfamily.net", origin: "http://127.0.0.1:8080", shortHost: "atc.li")
        #expect(rules.map(\.hostname) == ["attic.smithfamily.net", "attic.smithfamily.net", "atc.li", "atc.li", nil])
        #expect(rules[2].path == ShortLinks.pathPattern && rules[2].service == "http://127.0.0.1:8080")
        #expect(rules[3].service == "http_status:404")
        let pattern = try Regex(ShortLinks.pathPattern)
        #expect("/gBD64P1xllJr88WKwdOv2l".wholeMatch(of: pattern) != nil)
        #expect("/".wholeMatch(of: pattern) != nil)
        #expect("/admin/x".wholeMatch(of: pattern) == nil)
    }

    @Test func theAdminFormNeedsRemoteAccessFirst() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let web = WebTests()
            let cookie = try await web.signIn(app)
            try await app.settings.update { $0.remoteAdminAllowed = true }
            try await app.testing().test(.GET, "admin/links", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("Set up remote access first"))
            }
            try await app.settings.update { $0.remoteURL = "https://attic.smithfamily.net" }
            try await app.testing().test(.POST, "admin/short-links", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(["host": "https://Go.SmithFamily.net/"], as: .urlEncodedForm)
            }) { res in
                #expect(res.headers.first(name: .location) == "/admin/links?saved=1")
            }
            #expect(try await app.settings.current().shortLinks?.host == "go.smithfamily.net")
            try await app.testing().test(.GET, "admin/links", headers: web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("https://go.smithfamily.net/Xb7k2Qp9LmRt4VwZ8sYc1a"))
            }
            try await app.testing().test(.POST, "admin/short-links", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(["host": "attic.smithfamily.net"], as: .urlEncodedForm)
            }) { res in
                #expect(res.headers.first(name: .location)?.contains("error=") == true)
            }
            try await app.testing().test(.POST, "admin/short-links", headers: web.cookieHeaders(cookie), beforeRequest: { req in
                try req.content.encode(["remove": "1"], as: .urlEncodedForm)
            }) { _ in }
            #expect(try await app.settings.current().shortLinks == nil)
        }
    }
}
