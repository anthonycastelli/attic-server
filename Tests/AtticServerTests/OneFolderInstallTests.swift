@testable import AtticServer
import Testing

/// An install needs one folder: the index, the user and the HTTPS port are worked out.
struct OneFolderInstallTests {
    @Test func theIndexGoesInsideTheFilesFolderUnlessOneIsMounted() {
        let nested = AtticConfig.systemFolder(
            explicit: nil, dataPath: "/data", dataHostPath: "/volume1/Attic", systemHostPath: nil, isMounted: false,
        )
        #expect(nested.path == "/data/.attic/system")
        #expect(nested.hostPath == "/volume1/Attic/.attic/system")

        let mounted = AtticConfig.systemFolder(
            explicit: nil, dataPath: "/data", dataHostPath: "/volume1/Attic", systemHostPath: "/volume2/AtticSystem", isMounted: true,
        )
        #expect(mounted.path == "/system")
        #expect(mounted.hostPath == "/volume2/AtticSystem")

        let explicit = AtticConfig.systemFolder(
            explicit: "/srv/attic-system", dataPath: "/data", dataHostPath: nil, systemHostPath: nil, isMounted: true,
        )
        #expect(explicit.path == "/srv/attic-system")
        #expect(explicit.hostPath == nil)
    }

    @Test func mountPointsAreReadFromTheMountTable() {
        let table = """
        612 540 0:52 / / rw,relatime master:1 - overlay overlay rw
        620 612 8:3 /Attic /data rw,noatime - btrfs /dev/md2 rw
        621 612 8:3 /Attic\\040System /my\\040system rw,noatime - btrfs /dev/md2 rw
        """
        let points = DiskIO.mountPoints(inMountInfo: table)
        #expect(points.contains("/data"))
        #expect(points.contains("/my system"))
        #expect(!points.contains("/system"))
    }

    @Test func theWizardPicks443Or8443() async {
        let config = AtticConfig(dataPath: "/data", systemPath: "/system", isTesting: true)
        var settings = ServerSettings()

        let free = await HTTPSPort.suggestion(config: config, settings: settings, isInUse: { _ in false })
        #expect(free == .init(port: 443, reason: .free))
        let taken = await HTTPSPort.suggestion(config: config, settings: settings, isInUse: { $0 == 443 })
        #expect(taken == .init(port: 8443, reason: .taken))

        // Once chosen, the choice stands, even though Attic's own Caddy now holds the port.
        settings.setupStepsDone = ["unlock", "system-check", "storage", "home-network"]
        settings.httpsPort = 443
        let chosen = await HTTPSPort.suggestion(config: config, settings: settings, isInUse: { _ in true })
        #expect(chosen == .init(port: 443, reason: .chosen))

        let mapped = AtticConfig(dataPath: "/data", systemPath: "/system", httpsPort: 8443, isTesting: true)
        let fixed = await HTTPSPort.suggestion(config: mapped, settings: settings, isInUse: { _ in false })
        #expect(fixed == .init(port: 8443, reason: .fixed))
    }

    @Test func caddyListensOnTheWizardsPortAndWaitsForIt() throws {
        let config = AtticConfig(dataPath: "/data", systemPath: "/system", isTesting: true)
        var settings = ServerSettings()
        settings.httpsPort = 8443
        #expect(Helpers.caddyfile(settings: settings, config: config).contains("https_port 8443"))

        // Before the wizard's network step, Caddy doesn't start at all.
        #expect(try Helpers.caddySpec(settings: settings, config: config, cloudflareToken: nil) == nil)
    }
}
