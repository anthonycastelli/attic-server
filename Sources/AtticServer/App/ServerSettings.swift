import AtticAPI
import Fluent
import Foundation
import Vapor

/// Everything an admin can change in the console. Stored as one JSON row so adding a
/// setting needs no migration; every field has a working default.
public struct ServerSettings: Codable, Sendable, Equatable {
    public var name = "Attic"
    public var timeZone = "UTC"

    // Addresses
    /// The home address for browsers and links. With the server's own name it's plain HTTP,
    /// like `http://intersect.local:8080`, so no browser warns about a certificate; the
    /// apps use `lanSecureURL` instead. With a domain or a proxy it's their HTTPS address.
    public var lanURL: String?
    /// `https://attic.<your domain>` through Cloudflare, or the Tailscale name.
    public var remoteURL: String?
    public var lanCertificatePin: String?
    public var homeNetworkMode: HomeNetworkMode = .atticLocal
    public var httpsPort = 443

    // Storage
    public var defaultQuotaBytes: Int64? = 200 * 1_000_000_000
    /// Refuse uploads when the volume has less than this fraction free.
    public var reserveFraction = 0.05
    /// Versions kept per file; 0 turns versioning off.
    public var versionsToKeep = 10
    public var trashDays = 30

    // Features
    public var publicLinksEnabled = true
    public var defaultLinkExpiryDays = 30
    /// The longest a link can last; 0 means no limit, so people may choose "Never".
    public var maxLinkExpiryDays = 0
    public var mcpEnabled = true
    public var mcpAdminScopeAllowed = false
    /// Unused since the Server pages open at every address. Still saved, because 0.2.8 and
    /// earlier can't read settings without it, and going back to one must keep working.
    public var remoteAdminAllowed = false
    public var backupPath: String?

    // Email and push
    public var smtp: SMTPSettings?
    public var pushMode: PushMode = .relay

    // Sign-in with Google and Apple. Optional so settings saved before it still load.
    public var signIn: SignInSettings?

    // Remote access
    public var tailscale: TailscaleSettings?
    public var cloudflare: CloudflareSettings?
    /// Short domains for share links: `https://<host>/<code>`. The first is the default for
    /// accounts that haven't picked one. Optional so settings saved before it still load.
    public var shortDomains: [ShortLinkSettings]?
    /// The single short domain from before there could be several; read through
    /// `shortLinkDomains`, and cleared the first time the list is saved.
    public var shortLinks: ShortLinkSettings?

    // Setup
    public var setupComplete = false
    /// Steps the wizard has finished, by ID.
    public var setupStepsDone: [String] = []

    public init() {}

    public enum HomeNetworkMode: String, Codable, Sendable, CaseIterable {
        case atticLocal = "attic-local"
        case domain
        case ownProxy = "own-proxy"
    }

    public enum PushMode: String, Codable, Sendable, CaseIterable {
        case relay
        case ownKey = "own-key"
        case off
    }

    public struct SMTPSettings: Codable, Sendable, Equatable {
        public var host: String
        public var port: Int
        public var username: String
        /// Sealed with the server's encryption key.
        public var sealedPassword: String?
        public var from: String
        public var useTLS: Bool
    }

    public struct SignInSettings: Codable, Sendable, Equatable {
        /// Sign in with Apple from the Mac and iPhone apps.
        public var appleInApps = true
        /// The Services ID registered for the web pages (Sign in with Apple on the web).
        public var appleServicesID: String?
        /// A Google OAuth "Web application" client.
        public var googleClientID: String?
        /// Sealed with the server's encryption key.
        public var sealedGoogleClientSecret: String?

        public init() {}
    }

    public struct TailscaleSettings: Codable, Sendable, Equatable {
        public var sealedAuthKey: String?
        public var hostname: String
        public var tailnetName: String?
    }

    public struct CloudflareSettings: Codable, Sendable, Equatable {
        public var sealedToken: String
        public var accountID: String
        public var zoneID: String
        public var zoneName: String
        public var hostname: String
        public var tunnelID: String
        public var tunnelName: String
        /// The tunnel was created by Attic (not an existing one of the owner's).
        public var tunnelCreatedByAttic: Bool
        public var dnsRecordID: String?
        /// Sealed connector token for the built-in cloudflared.
        public var sealedTunnelToken: String?
        public var lastCheckAt: Date?
        public var lastCheckProblem: String?
        /// Which `CloudflareAPI.ingress` rules the tunnel has; nil from before they were counted.
        public var ingressVersion: Int?
    }

    public struct ShortLinkSettings: Codable, Sendable, Equatable {
        /// Just the host, like `atc.li` or `go.smithfamily.net`.
        public var host: String
        /// Set when Attic added the DNS record and tunnel route in Cloudflare itself.
        public var zoneID: String?
        public var dnsRecordID: String?
    }

    /// Every short domain, the default first.
    public var shortLinkDomains: [ShortLinkSettings] {
        self.shortDomains ?? self.shortLinks.map { [$0] } ?? []
    }

    public mutating func setShortLinkDomains(_ domains: [ShortLinkSettings]) {
        self.shortDomains = domains
        self.shortLinks = nil
    }

    /// `https://<short host>` for an account's choice: its own pick while the domain is
    /// still set up, `nil` when it turned short links off, otherwise the default domain.
    /// Short links need remote access, since they send people on to the public address.
    public func shortLinkBaseURL(choice: String?) -> URL? {
        guard self.remoteBaseURL != nil, choice != ShortLinks.off else { return nil }
        let domains = self.shortLinkDomains
        let host = domains.first { $0.host == choice }?.host ?? domains.first?.host
        return host.flatMap { URL(string: "https://\($0)") }
    }

    public var lanBaseURL: URL? { self.lanURL.flatMap(URL.init(string:)) }
    public var remoteBaseURL: URL? { self.remoteURL.flatMap(URL.init(string:)) }

    /// The address links are built from: remote when set up, otherwise home.
    public var publicBaseURL: URL? { self.remoteBaseURL ?? self.lanBaseURL }

    /// The plain-HTTP home address on the server's own name.
    public static func homeHTTPURL(host: String, port: Int) -> String {
        port == 80 ? "http://\(host)" : "http://\(host):\(port)"
    }

    /// The apps' home address with the server's own name: Caddy's HTTPS on `httpsPort`,
    /// with a certificate from Attic's own authority that the apps pin. Browsers use the
    /// plain-HTTP `lanURL` instead, since they'd warn about that certificate.
    public func lanSecureURL(httpsPort: Int) -> URL? {
        guard self.homeNetworkMode == .atticLocal,
              self.setupComplete || self.setupStepsDone.contains("home-network"),
              let host = self.lanBaseURL?.host() else { return nil }
        return URL(string: httpsPort == 443 ? "https://\(host)" : "https://\(host):\(httpsPort)")
    }

    /// Servers set up before 0.1.3 gave the server's own name an HTTPS home address, which
    /// browsers warned about. It becomes the plain-HTTP one; the apps move to
    /// `lanSecureURL` on their own. Returns whether anything changed.
    public mutating func moveHomeToHTTP(httpPort: Int) -> Bool {
        guard self.homeNetworkMode == .atticLocal, let url = self.lanBaseURL, url.scheme == "https",
              let host = url.host() else { return false }
        self.lanURL = Self.homeHTTPURL(host: host, port: httpPort)
        return true
    }
}

final class SettingRecord: Model, @unchecked Sendable {
    static let schema = "settings"

    @ID(custom: "key", generatedBy: .user) var id: String?
    @Field(key: "value") var value: String

    init() {}

    init(key: String, value: String) {
        self.id = key
        self.value = value
    }
}

struct CreateSettings: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(SettingRecord.schema)
            .field("key", .string, .identifier(auto: false))
            .field("value", .string, .required)
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(SettingRecord.schema).delete()
    }
}

/// Caches the settings in memory; every change is written through to the database.
public actor SettingsStore {
    private let database: any Database
    private var cached: ServerSettings?
    private static let key = "server"
    /// An actor lets other calls in at each `await`: without this, two changes made at once
    /// both start from the same settings and the second drops the first.
    private let updates = AsyncLock()

    init(database: any Database) {
        self.database = database
    }

    public func current() async throws -> ServerSettings {
        if let cached { return cached }
        let settings: ServerSettings
        if let record = try await SettingRecord.find(Self.key, on: self.database) {
            settings = try JSONDecoder().decode(ServerSettings.self, from: Data(record.value.utf8))
        } else {
            settings = ServerSettings()
        }
        self.cached = settings
        return settings
    }

    @discardableResult
    public func update(_ change: (inout ServerSettings) throws -> Void) async throws -> ServerSettings {
        await self.updates.lock()
        do {
            let settings = try await self.updateAlone(change)
            await self.updates.unlock()
            return settings
        } catch {
            await self.updates.unlock()
            throw error
        }
    }

    private func updateAlone(_ change: (inout ServerSettings) throws -> Void) async throws -> ServerSettings {
        var settings = try await self.current()
        try change(&settings)
        let json = try String(decoding: JSONEncoder().encode(settings), as: UTF8.self)
        if let record = try await SettingRecord.find(Self.key, on: self.database) {
            record.value = json
            try await record.update(on: self.database)
        } else {
            try await SettingRecord(key: Self.key, value: json).create(on: self.database)
        }
        self.cached = settings
        return settings
    }
}

extension Application {
    private struct SettingsKey: StorageKey {
        typealias Value = SettingsStore
    }

    public var settings: SettingsStore {
        if let store = self.storage[SettingsKey.self] { return store }
        let store = SettingsStore(database: self.db)
        self.storage[SettingsKey.self] = store
        return store
    }

    private struct IdentityKey: StorageKey {
        typealias Value = ServerIdentity
    }

    public var identity: ServerIdentity {
        get {
            guard let identity = self.storage[IdentityKey.self] else {
                fatalError("ServerIdentity is loaded in configure(_:config:)")
            }
            return identity
        }
        set { self.storage[IdentityKey.self] = newValue }
    }

    private struct StartedKey: StorageKey {
        typealias Value = Date
    }

    public var startedAt: Date {
        get { self.storage[StartedKey.self] ?? Date() }
        set { self.storage[StartedKey.self] = newValue }
    }
}

extension Request {
    public var settings: SettingsStore { self.application.settings }
    public var attic: AtticConfig { self.application.attic }
}
