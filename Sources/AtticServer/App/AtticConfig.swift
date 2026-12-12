import Foundation
import Vapor

/// The few settings that must be known before the database opens. Everything else lives
/// in `ServerSettings` and is changed from the web console, not from the environment.
public struct AtticConfig: Sendable {
    /// Where users' files live (`/data` in the container).
    public var dataPath: String
    /// Where the index, logs and backups live (`/system`, ideally on NVMe).
    public var systemPath: String
    /// The NAS folders mounted at `/data` and `/system`, which a container can't see for
    /// itself: the compose file passes them in so the wizard can name the real folders.
    public var dataHostPath: String?
    public var systemHostPath: String?
    /// Port Vapor listens on for plain HTTP: the setup wizard and Caddy's upstream.
    public var httpPort: Int
    public var httpHost: String
    /// Port the built-in Caddy listens on for HTTPS. 443 with host networking, or 8443
    /// when the NAS's own interface already has 443 (or with Docker port mapping).
    public var httpsPort: Int
    /// `--dev`: fakes for every outside dependency, an in-memory database and seeded data.
    public var isDevelopment: Bool
    /// Tests: in-memory database, no background jobs.
    public var isTesting: Bool
    /// Start the inotify watcher and reconciliation scans.
    public var watcherEnabled: Bool
    /// Run Caddy, cloudflared and Tailscale as helper processes.
    public var helpersEnabled: Bool
    public var version: String
    /// False for `attic doctor` and the other one-off commands: no jobs, helpers or watcher.
    public var runsServer = true

    public init(
        dataPath: String,
        systemPath: String,
        httpPort: Int = 8080,
        httpHost: String = "0.0.0.0",
        httpsPort: Int = 8443,
        isDevelopment: Bool = false,
        isTesting: Bool = false,
        watcherEnabled: Bool = true,
        helpersEnabled: Bool = true,
        version: String = AtticConfig.currentVersion,
        dataHostPath: String? = nil,
        systemHostPath: String? = nil,
    ) {
        self.dataPath = dataPath
        self.systemPath = systemPath
        self.dataHostPath = dataHostPath
        self.systemHostPath = systemHostPath
        self.httpPort = httpPort
        self.httpHost = httpHost
        self.httpsPort = httpsPort
        self.isDevelopment = isDevelopment
        self.isTesting = isTesting
        self.watcherEnabled = watcherEnabled
        self.helpersEnabled = helpersEnabled
        self.version = version
    }

    public static let currentVersion = "0.1.0"

    /// Reads `ATTIC_*` variables, with the container's paths as defaults.
    public static func fromEnvironment(isDevelopment: Bool) -> AtticConfig {
        let env = ProcessInfo.processInfo.environment
        func flag(_ key: String, default value: Bool) -> Bool {
            guard let raw = env[key]?.lowercased() else { return value }
            return ["1", "true", "yes", "on"].contains(raw)
        }
        func hostPath(_ key: String) -> String? {
            guard let raw = env[key]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
            return raw
        }
        if isDevelopment {
            let root = env["ATTIC_DEV_ROOT"] ?? NSTemporaryDirectory() + "attic-dev"
            return AtticConfig(
                dataPath: root + "/data",
                systemPath: root + "/system",
                httpPort: Int(env["ATTIC_HTTP_PORT"] ?? "") ?? 8080,
                // Overridable so the Docker dev stack can listen on all interfaces and
                // watch for edits made over Samba.
                httpHost: env["ATTIC_HTTP_HOST"] ?? "127.0.0.1",
                isDevelopment: true,
                watcherEnabled: flag("ATTIC_WATCHER", default: false),
                helpersEnabled: false,
            )
        }
        return AtticConfig(
            dataPath: env["ATTIC_DATA_PATH"] ?? "/data",
            systemPath: env["ATTIC_SYSTEM_PATH"] ?? "/system",
            httpPort: Int(env["ATTIC_HTTP_PORT"] ?? "") ?? 8080,
            httpHost: env["ATTIC_HTTP_HOST"] ?? "0.0.0.0",
            httpsPort: Int(env["ATTIC_HTTPS_PORT"] ?? "") ?? 8443,
            watcherEnabled: flag("ATTIC_WATCHER", default: true),
            helpersEnabled: flag("ATTIC_HELPERS", default: true),
            dataHostPath: hostPath("ATTIC_DATA_HOST_PATH"),
            systemHostPath: hostPath("ATTIC_SYSTEM_HOST_PATH"),
        )
    }

    // MARK: - Paths

    /// The files folder as the person setting up knows it: the NAS path when the compose
    /// file passed it in, else the path Attic sees.
    public var dataDisplayPath: String { self.dataHostPath ?? self.dataPath }
    public var systemDisplayPath: String { self.systemHostPath ?? self.systemPath }

    public var usersPath: String { self.dataPath + "/users" }
    public var sharedPath: String { self.dataPath + "/shared" }
    /// Same volume as the files, so commits, versions and deletes are instant renames.
    public var internalPath: String { self.dataPath + "/.attic" }
    public var uploadsPath: String { self.internalPath + "/tmp" }
    public var versionsPath: String { self.internalPath + "/versions" }
    public var trashPath: String { self.internalPath + "/trash" }
    public var databasePath: String { self.systemPath + "/attic.sqlite" }
    public var backupsPath: String { self.systemPath + "/backups" }
    public var logsPath: String { self.systemPath + "/logs" }
    public var identityPath: String { self.systemPath + "/identity.json" }
    public var helpersPath: String { self.systemPath + "/helpers" }

    /// Creates every folder the server writes to.
    public func createDirectories() throws {
        let manager = FileManager.default
        for path in [
            self.usersPath, self.sharedPath, self.uploadsPath, self.versionsPath, self.trashPath,
            self.systemPath, self.backupsPath, self.logsPath, self.helpersPath,
        ] {
            try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
    }
}

extension Application {
    private struct ConfigKey: StorageKey {
        typealias Value = AtticConfig
    }

    public var attic: AtticConfig {
        get {
            guard let config = self.storage[ConfigKey.self] else {
                fatalError("AtticConfig is set in configure(_:config:)")
            }
            return config
        }
        set { self.storage[ConfigKey.self] = newValue }
    }
}
