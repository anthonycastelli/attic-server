@testable import AtticServer
import Foundation
import Testing

struct HelpersTests {
    let config = AtticConfig(dataPath: "/data", systemPath: "/system", httpsPort: 443, isTesting: true)

    @Test func caddyServesAtticLocalWithItsOwnAuthority() {
        let file = Helpers.caddyfile(settings: ServerSettings(), config: self.config)
        // The server's own .local name is always covered, so the NAS's name works. (In a
        // container with its own hostname, that name falls back to attic.local.)
        #expect(file.contains("attic.local, localhost"))
        #expect(file.contains(SetupLifecycle.localName()))
        #expect(file.contains("tls internal"))
        #expect(file.contains("https_port 443"))
        #expect(file.contains("reverse_proxy 127.0.0.1:8080"))
    }

    @Test func caddyAddsTheLANHostAndUsesTheDNSChallengeForADomain() {
        var settings = ServerSettings()
        settings.homeNetworkMode = .domain
        settings.lanURL = "https://attic.smithfamily.net"
        let file = Helpers.caddyfile(settings: settings, config: self.config)
        #expect(file.contains("attic.local, localhost, attic.smithfamily.net"))
        #expect(file.contains("dns cloudflare {env.CF_API_TOKEN}"))
    }

    @Test func theAppsGetTheRootOfCaddysOwnAuthority() throws {
        let system = FileManager.default.temporaryDirectory.path + "/attic-root-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: system) }
        let config = AtticConfig(dataPath: "/data", systemPath: system, httpsPort: 443, isTesting: true)
        var settings = ServerSettings()
        settings.homeNetworkMode = .atticLocal
        // Caddy hasn't made it yet.
        #expect(Helpers.lanRootCertificate(settings: settings, config: config) == nil)

        let folder = config.helpersPath + "/caddy/pki/authorities/local"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let der = Data((0..<100).map { UInt8($0) })
        let pem = "-----BEGIN CERTIFICATE-----\n" + der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----\n"
        try pem.write(toFile: folder + "/root.crt", atomically: true, encoding: .utf8)
        #expect(Helpers.lanRootCertificate(settings: settings, config: config) == der)

        // A domain's certificate is one every device trusts already.
        settings.homeNetworkMode = .domain
        #expect(Helpers.lanRootCertificate(settings: settings, config: config) == nil)
    }
}
