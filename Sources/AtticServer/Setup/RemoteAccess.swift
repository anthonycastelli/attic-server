import AtticAPI
import Foundation
import Vapor

/// Away-from-home access: none, a Cloudflare tunnel, Tailscale or the owner's own proxy.
/// The setup wizard's Network step and Server › Network both change it through `apply`, so
/// switching, turning it off or replacing a token works the same in both places.
enum RemoteAccess {
    enum Mode: String, Sendable, CaseIterable {
        case home
        case cloudflare
        case tailscale
        case ownProxy = "own-proxy"
    }

    /// What the form asked for. Secrets are only ever passed in, never shown again.
    struct Choice: Sendable {
        var mode: Mode
        var apiToken: String?
        var publicHostname: String?
        var authKey: String?
        var tailnetName: String?
        var proxyURL: String?
    }

    typealias Event = CloudflareProvisioner.Event

    static func mode(of settings: ServerSettings) -> Mode {
        if settings.cloudflare != nil { return .cloudflare }
        if settings.tailscale != nil { return .tailscale }
        return settings.remoteURL == nil ? .home : .ownProxy
    }

    /// Makes `choice` the remote access, removing whatever it replaces: the old tunnel and
    /// its DNS records, or this server's place on the tailnet. Then the helpers follow the
    /// settings, and links follow `remoteURL`. `record` gets what happened, as it happens,
    /// even when a step fails and this throws.
    static func apply(
        _ choice: Choice,
        app: Application,
        client: any Client,
        record: @Sendable ([Event]) async -> Void,
    ) async throws {
        let settings = try await app.settings.current()
        switch choice.mode {
        case .cloudflare:
            let host = Self.clean(choice.publicHostname)
            let token = Self.clean(choice.apiToken, lowercase: false)
            guard host.contains(".") else {
                throw AtticError(.badRequest, "Enter the public address, like attic.yourdomain.com.")
            }
            if let existing = settings.cloudflare, existing.hostname == host {
                // Same address: keep the tunnel. A new token replaces the saved one.
                if !token.isEmpty {
                    let api = CloudflareAPI(token: token, client: client)
                    try await api.verifyToken()
                    _ = try await api.zone(for: host)
                    let sealed = try app.identity.seal(token)
                    _ = try await app.settings.update { $0.cloudflare?.sealedToken = sealed }
                    await record([Self.event("token", "replaced; the tunnel stays")])
                }
                try? await app.syncHelpers()
                await record(await Self.checkCloudflare(app: app, client: client))
                return
            }
            guard !token.isEmpty else {
                throw AtticError(.badRequest, "Paste a Cloudflare API token and the public address, like attic.yourdomain.com.")
            }
            // A mistyped token or address shouldn't cost the way in that works now.
            let api = CloudflareAPI(token: token, client: client)
            try await api.verifyToken()
            _ = try await api.zone(for: host)
            // Cloudflare refuses a second tunnel of the same name and a second record for a
            // name, so the old ones go first.
            await Self.removeCloudflare(app: app, client: client, record: record)
            await Self.removeTailscale(app: app, record: record)
            var provisioner = CloudflareProvisioner(app: app, api: api)
            do {
                let cloudflare = try await provisioner.provision(hostname: host)
                _ = try await app.settings.update {
                    $0.cloudflare = cloudflare
                    $0.tailscale = nil
                    $0.remoteURL = "https://\(host)"
                }
                try? await app.syncHelpers()
                await Self.noteCheck(await provisioner.verify(hostname: host), app: app)
            } catch {
                await record(provisioner.events)
                throw error
            }
            await record(provisioner.events)

        case .tailscale:
            let host = Self.clean(choice.tailnetName)
            let key = Self.clean(choice.authKey, lowercase: false)
            guard host.contains(".") else {
                throw AtticError(.badRequest, "Enter the machine's full name, like attic.tail1234.ts.net.")
            }
            let machine = String(host.split(separator: ".").first ?? "attic")
            let tailnet = host.split(separator: ".").dropFirst().joined(separator: ".")
            let existing = settings.tailscale
            let sameMachine = existing.map { $0.hostname == machine && $0.tailnetName == tailnet } ?? false
            if key.isEmpty, sameMachine {
                // Nothing new to sign in with: check it's still connected.
                try? await app.syncHelpers()
                await record([await Self.tailscaleStatus(app: app)])
                return
            }
            guard key.hasPrefix("tskey-") else {
                throw AtticError(.badRequest, "Paste a Tailscale auth key (tskey-…) and the machine's full name, like attic.tail1234.ts.net.")
            }
            await Self.removeCloudflare(app: app, client: client, record: record)
            let sealed = try app.identity.seal(key)
            _ = try await app.settings.update {
                $0.tailscale = .init(sealedAuthKey: sealed, hostname: machine, tailnetName: tailnet)
                $0.cloudflare = nil
                $0.remoteURL = "https://\(host)"
            }
            try? await app.syncHelpers()
            // A new key or name signs this server in again as that machine.
            var arguments = ["up", "--authkey=\(key)", "--hostname=\(machine)"]
            if existing != nil { arguments.append("--force-reauth") }
            let result = try? await Helpers.tailscale(arguments, config: app.attic)
            await record([Self.event("tailscale", result == nil ? "couldn't reach tailscaled" : "connected as \(host)", ok: result != nil)])

        case .ownProxy:
            guard let proxy = choice.proxyURL?.trimmingCharacters(in: .whitespaces), let url = URL(string: proxy),
                  url.scheme == "https", url.host() != nil
            else {
                throw AtticError(.badRequest, "Enter the HTTPS address your proxy serves Attic at.")
            }
            await Self.removeCloudflare(app: app, client: client, record: record)
            await Self.removeTailscale(app: app, record: record)
            _ = try await app.settings.update {
                $0.remoteURL = url.absoluteString
                $0.cloudflare = nil
                $0.tailscale = nil
            }
            try? await app.syncHelpers()
            await record([Self.event("proxy", "away from home, apps use \(url.absoluteString)")])

        case .home:
            let had = settings.remoteURL != nil || settings.cloudflare != nil || settings.tailscale != nil
            await Self.removeCloudflare(app: app, client: client, record: record)
            await Self.removeTailscale(app: app, record: record)
            _ = try await app.settings.update {
                $0.remoteURL = nil
                $0.cloudflare = nil
                $0.tailscale = nil
            }
            try? await app.syncHelpers()
            if had { await record([Self.event("remote", "off; Attic is home only")]) }
        }
    }

    /// Stops the connector, then deletes the tunnel, its DNS record and the short domains'
    /// records that Attic created. Best effort: anything Cloudflare refuses is logged, to
    /// remove in its dashboard, and the setting goes either way.
    static func removeCloudflare(app: Application, client: any Client, record: @Sendable ([Event]) async -> Void) async {
        guard let settings = try? await app.settings.current(), let cloudflare = settings.cloudflare else { return }
        let managed = settings.shortLinkDomains.filter { $0.dnsRecordID != nil }
        _ = try? await app.settings.update {
            $0.cloudflare = nil
            $0.remoteURL = nil
            // Those short domains pointed at this tunnel; others stay, to point elsewhere.
            $0.setShortLinkDomains($0.shortLinkDomains.filter { $0.dnsRecordID == nil })
        }
        // The tunnel can't be deleted while cloudflared holds it open.
        try? await app.syncHelpers()
        var events: [Event] = []
        guard let token = try? app.identity.open(cloudflare.sealedToken) else {
            await record([Self.event("cloudflare", "couldn't open the saved token; remove tunnel \(cloudflare.tunnelName) in the dashboard", ok: false)])
            return
        }
        let api = CloudflareAPI(token: token, client: client)
        for short in managed {
            if let zone = short.zoneID, let id = short.dnsRecordID {
                let removed = (try? await api.deleteRecord(zone: zone, record: id)) != nil
                events.append(Self.event("dns", removed ? "removed \(short.host)" : "couldn't remove \(short.host)", ok: removed))
            }
        }
        if let id = cloudflare.dnsRecordID {
            let removed = (try? await api.deleteRecord(zone: cloudflare.zoneID, record: id)) != nil
            events.append(Self.event("dns", removed ? "removed \(cloudflare.hostname)" : "couldn't remove \(cloudflare.hostname)", ok: removed))
        }
        if cloudflare.tunnelCreatedByAttic {
            try? await api.cleanUpConnections(account: cloudflare.accountID, tunnel: cloudflare.tunnelID)
            let removed = (try? await api.deleteTunnel(account: cloudflare.accountID, tunnel: cloudflare.tunnelID)) != nil
            events.append(Self.event("tunnel", removed ? "removed \(cloudflare.tunnelName)" : "couldn't remove \(cloudflare.tunnelName); delete it in the Cloudflare dashboard", ok: removed))
        }
        await record(events)
    }

    /// Tests the tunnel's public paths from outside and saves how it went for the status.
    static func checkCloudflare(app: Application, client: any Client) async -> [Event] {
        guard let host = try? await app.settings.current().cloudflare?.hostname else { return [] }
        var provisioner = CloudflareProvisioner(app: app, api: CloudflareAPI(token: "", client: client))
        if let updated = await CloudflareAPI.updateTunnelRules(app: app, client: client) { provisioner.events.append(updated) }
        await Self.noteCheck(await provisioner.verify(hostname: host), app: app)
        return provisioner.events
    }

    static func noteCheck(_ ok: Bool, app: Application) async {
        _ = try? await app.settings.update {
            $0.cloudflare?.lastCheckAt = Date()
            $0.cloudflare?.lastCheckProblem = ok ? nil
                : "Attic didn't answer through the tunnel. It can take a minute after a change; choose Check Again, or look at the tunnel in the Cloudflare dashboard."
        }
    }

    /// Takes this server off the tailnet, then stops tailscaled.
    static func removeTailscale(app: Application, record: @Sendable ([Event]) async -> Void) async {
        guard let settings = try? await app.settings.current(), settings.tailscale != nil else { return }
        let loggedOut = (try? await Helpers.tailscale(["logout"], config: app.attic)) != nil
        _ = try? await app.settings.update {
            $0.tailscale = nil
            $0.remoteURL = nil
        }
        try? await app.syncHelpers()
        await record([Self.event("tailscale", loggedOut ? "left the tailnet" : "couldn't reach tailscaled; remove the machine in the Tailscale admin console", ok: loggedOut)])
    }

    /// Whether this server is on the tailnet now.
    static func tailscaleStatus(app: Application) async -> Event {
        guard let output = try? await Helpers.tailscale(["status", "--json"], config: app.attic) else {
            return Self.event("tailscale", "couldn't reach tailscaled", ok: false)
        }
        let running = output.contains(#""BackendState": "Running""#) || output.contains(#""BackendState":"Running""#)
        return Self.event("tailscale", running ? "connected" : "not connected; paste a new auth key", ok: running)
    }

    /// The last lines a helper wrote, without anything that looks like a secret.
    static func helperLog(_ name: String, app: Application, lines: Int = 12) -> [String] {
        guard let data = FileManager.default.contents(atPath: app.attic.logsPath + "/\(name).log") else { return [] }
        return String(decoding: data.suffix(16_384), as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { line in
                let lower = line.lowercased()
                return !lower.contains("tskey") && !lower.contains("token") && !lower.contains("secret")
            }
            .suffix(lines)
            .map { String($0.prefix(300)) }
    }

    static func event(_ area: String, _ text: String, ok: Bool = true) -> Event {
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        return Event(time: time, area: area, text: text, ok: ok)
    }

    private static func clean(_ value: String?, lowercase: Bool = true) -> String {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return lowercase ? text.lowercased() : text
    }
}

/// What the last remote-access change did, for Server › Network, and whether one is running.
actor RemoteAccessLog {
    private(set) var events: [RemoteAccess.Event] = []
    private var busy = false

    /// Starts a change, or returns false while another is still running.
    func begin() -> Bool {
        guard !self.busy else { return false }
        self.busy = true
        self.events = []
        return true
    }

    var isBusy: Bool { self.busy }
    func end() { self.busy = false }
    func add(_ new: [RemoteAccess.Event]) { self.events += new }
}

extension Application {
    private struct RemoteAccessLogKey: StorageKey {
        typealias Value = RemoteAccessLog
    }

    var remoteAccessLog: RemoteAccessLog {
        if let log = self.storage[RemoteAccessLogKey.self] { return log }
        let log = RemoteAccessLog()
        self.storage[RemoteAccessLogKey.self] = log
        return log
    }
}
