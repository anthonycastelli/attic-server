import Foundation
import Vapor

/// Builds the helper processes' configuration from the server's settings.
enum Helpers {
    static let caddyBinary = "/usr/bin/caddy"
    static let cloudflaredBinary = "/usr/local/bin/cloudflared"
    static let tailscaledBinary = "/usr/sbin/tailscaled"
    static let tailscaleBinary = "/usr/bin/tailscale"

    /// Caddy terminates HTTPS on the LAN with its own internal certificate authority, for
    /// the apps, which pin it (browsers at home use plain HTTP), and proxies to Vapor on
    /// 127.0.0.1. With a domain for home, it gets a Let's Encrypt
    /// certificate through Cloudflare's DNS challenge instead.
    static func caddyfile(settings: ServerSettings, config: AtticConfig) -> String {
        let upstream = "127.0.0.1:\(config.httpPort)"
        // The chosen home name, plus the server's own .local name and address, so any of
        // them works in a browser or the apps.
        var hosts = ["attic.local", "localhost"]
        for host in [settings.lanBaseURL?.host(), SetupLifecycle.localName(), SetupLifecycle.lanAddress()].compactMap({ $0 })
        where !hosts.contains(host) {
            hosts.append(host)
        }
        // Caddy listens on the port the wizard chose (443, or 8443 when the NAS's own
        // interface has 443), unless ATTIC_HTTPS_PORT sets it for Docker port mapping.
        let siteAddresses = hosts.joined(separator: ", ")
        let tls: String =
            switch settings.homeNetworkMode {
            case .domain: "tls {\n\t\tdns cloudflare {env.CF_API_TOKEN}\n\t}"
            case .atticLocal, .ownProxy: "tls internal"
            }
        return """
        {
        \tadmin off
        \thttps_port \(config.httpsPort ?? settings.httpsPort)
        \thttp_port 8081
        \tstorage file_system \(config.helpersPath)/caddy
        \tauto_https disable_redirects
        \tskip_install_trust
        }

        \(siteAddresses) {
        \t\(tls)
        \tencode zstd gzip
        \treverse_proxy \(upstream) {
        \t\theader_up X-Forwarded-Proto https
        \t\tflush_interval -1
        \t\ttransport http {
        \t\t\tread_timeout 120s
        \t\t}
        \t}
        }

        """
    }

    /// The root certificate (DER) of Caddy's own authority, for the apps to trust. Caddy sends
    /// only the certificates under it, which it replaces every few days. Nil when Attic's home
    /// address doesn't use that authority, or Caddy hasn't made it yet.
    static func lanRootCertificate(settings: ServerSettings, config: AtticConfig) -> Data? {
        guard settings.homeNetworkMode == .atticLocal else { return nil }
        let path = config.helpersPath + "/caddy/pki/authorities/local/root.crt"
        guard let pem = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let lines = pem.split(whereSeparator: \.isNewline)
        guard let start = lines.firstIndex(of: "-----BEGIN CERTIFICATE-----"),
              let end = lines[start...].firstIndex(of: "-----END CERTIFICATE-----")
        else { return nil }
        return Data(base64Encoded: lines[(start + 1)..<end].joined())
    }

    static func caddySpec(
        settings: ServerSettings,
        config: AtticConfig,
        cloudflareToken: String?,
    ) throws -> HelperSpec? {
        guard settings.homeNetworkMode != .ownProxy else { return nil }
        // Not before the wizard picks a port: Caddy holding 443 would make the wizard think
        // the NAS's own interface has it.
        guard settings.setupComplete || settings.setupStepsDone.contains("home-network") else { return nil }
        let path = config.helpersPath + "/Caddyfile"
        try self.caddyfile(settings: settings, config: config).write(toFile: path, atomically: true, encoding: .utf8)
        var environment: [String: String] = ["HOME": config.helpersPath]
        if settings.homeNetworkMode == .domain, let cloudflareToken {
            // Only used for the DNS challenge.
            environment["CF_API_TOKEN"] = cloudflareToken
        }
        return HelperSpec(
            name: "caddy",
            executable: self.caddyBinary,
            arguments: ["run", "--config", path, "--adapter", "caddyfile"],
            environment: environment,
        )
    }

    static func cloudflaredSpec(tunnelToken: String) -> HelperSpec {
        HelperSpec(
            name: "cloudflared",
            executable: self.cloudflaredBinary,
            arguments: ["tunnel", "--no-autoupdate", "run"],
            // Keeps the token out of the process list.
            environment: ["TUNNEL_TOKEN": tunnelToken],
        )
    }

    /// Userspace networking needs no extra privileges inside the container.
    static func tailscaledSpec(config: AtticConfig) -> HelperSpec {
        HelperSpec(
            name: "tailscaled",
            executable: self.tailscaledBinary,
            arguments: [
                "--tun=userspace-networking",
                "--statedir=\(config.helpersPath)/tailscale",
                "--socket=\(config.helpersPath)/tailscale/tailscaled.sock",
            ],
        )
    }

    /// Runs one `tailscale` CLI command against the built-in daemon.
    static func tailscale(_ arguments: [String], config: AtticConfig) async throws -> String {
        try await self.run(
            self.tailscaleBinary,
            ["--socket=\(config.helpersPath)/tailscale/tailscaled.sock"] + arguments,
        )
    }

    struct CommandFailed: Error, CustomStringConvertible {
        var command: String
        var status: Int32
        var output: String
        var description: String { "\(self.command) exited with \(self.status): \(self.output)" }
    }

    /// Runs a short command and returns its output.
    static func run(_ executable: String, _ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { process in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(decoding: data, as: UTF8.self)
                if process.terminationStatus == 0 {
                    continuation.resume(returning: output)
                } else {
                    continuation.resume(throwing: CommandFailed(
                        command: ([executable] + arguments).joined(separator: " "),
                        status: process.terminationStatus,
                        output: output,
                    ))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

extension Application {
    private struct SupervisorKey: StorageKey {
        typealias Value = HelperSupervisor
    }

    public var helpers: HelperSupervisor {
        if let supervisor = self.storage[SupervisorKey.self] { return supervisor }
        let supervisor = HelperSupervisor(
            logDirectory: self.attic.logsPath,
            enabled: self.attic.helpersEnabled,
            logger: self.logger,
        )
        self.storage[SupervisorKey.self] = supervisor
        return supervisor
    }

    /// Brings the helpers in line with the settings: called at start-up and after the
    /// wizard or console changes anything they depend on.
    public func syncHelpers() async throws {
        let settings = try await self.settings.current()
        let config = self.attic
        // The wizard's network step is what lets the apps find the server: say so now
        // rather than at the next periodic check.
        Task { await self.syncBonjour() }
        let cloudflareToken = try settings.cloudflare.map { try self.identity.open($0.sealedToken) }
        if let caddy = try Helpers.caddySpec(settings: settings, config: config, cloudflareToken: cloudflareToken) {
            await self.helpers.ensure(caddy)
        } else {
            await self.helpers.stop("caddy")
        }
        if let sealed = settings.cloudflare?.sealedTunnelToken, settings.cloudflare?.tunnelCreatedByAttic == true {
            let token = try self.identity.open(sealed)
            await self.helpers.ensure(Helpers.cloudflaredSpec(tunnelToken: token))
        } else {
            await self.helpers.stop("cloudflared")
        }
        if settings.tailscale != nil {
            try? FileManager.default.createDirectory(
                atPath: config.helpersPath + "/tailscale",
                withIntermediateDirectories: true,
            )
            await self.helpers.ensure(Helpers.tailscaledSpec(config: config))
        } else {
            await self.helpers.stop("tailscaled")
        }
    }
}

/// Starts the helpers once the server is up and stops them on shutdown.
struct HelpersLifecycle: LifecycleHandler {
    func didBootAsync(_ application: Application) async throws {
        guard application.attic.helpersEnabled else { return }
        do {
            try await application.syncHelpers()
        } catch {
            application.logger.error("Could not start helpers: \(error)")
        }
    }

    func shutdownAsync(_ application: Application) async {
        await application.helpers.stopAll()
    }
}
