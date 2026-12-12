@testable import AtticServer
import Testing

struct HelpersTests {
    let config = AtticConfig(dataPath: "/data", systemPath: "/system", httpsPort: 443, isTesting: true)

    @Test func caddyServesAtticLocalWithItsOwnAuthority() {
        let file = Helpers.caddyfile(settings: ServerSettings(), config: self.config)
        // The server's own .local name is always covered, so the NAS's name works.
        #expect(file.contains("attic.local, localhost, \(SetupLifecycle.localName())"))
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
}
