import AtticAPI
import Foundation
import Vapor

/// Knows the newest Attic release: it reads the server repo's latest GitHub release when
/// the server starts and every six hours after. The apps learn it through `ServerInfo`, the
/// web app through the session and Server › Update.
///
/// `ATTIC_UPDATE_CHECK=off` stops the checks (nothing is sent to GitHub then),
/// `ATTIC_GITHUB_REPO` points them at another repository, and `ATTIC_GITHUB_API` at another
/// GitHub API (GitHub Enterprise, or a stand-in for testing updates).
actor ServerUpdates {
    struct Release: Codable, Sendable {
        var version: String
        var url: URL?
        var publishedAt: Date?
        /// The release notes, Markdown.
        var notes: String?

        var api: ServerRelease { ServerRelease(version: self.version, url: self.url, publishedAt: self.publishedAt) }
    }

    static let interval: Duration = .seconds(6 * 3600)

    let repository: String
    let apiBase: String
    let isEnabled: Bool
    private(set) var latest: Release?
    private(set) var checkedAt: Date?
    private(set) var lastError: String?
    private var task: Task<Void, Never>?
    private var checking: Task<Void, Never>?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let repo = environment["ATTIC_GITHUB_REPO"]?.trimmingCharacters(in: .whitespaces) ?? ""
        self.repository = repo.isEmpty ? "anthonycastelli/attic-server" : repo
        let api = environment["ATTIC_GITHUB_API"]?.trimmingCharacters(in: .whitespaces) ?? ""
        self.apiBase = api.isEmpty ? "https://api.github.com" : (api.hasSuffix("/") ? String(api.dropLast()) : api)
        let flag = environment["ATTIC_UPDATE_CHECK"]?.lowercased() ?? ""
        self.isEnabled = !["0", "false", "no", "off"].contains(flag)
    }

    static let marker = "update.latest-release"

    func start(_ app: Application) async {
        guard self.isEnabled, self.task == nil else { return }
        // What the last check found, so a server that just restarted (after an update,
        // say) knows it before it asks again.
        if self.latest == nil, let saved = try? await app.marker(Self.marker), let data = saved.data(using: .utf8),
           let release = try? AtticJSON.makeDecoder().decode(Release.self, from: data)
        {
            self.latest = release
        }
        self.task = Task { [weak self] in
            // Let the server settle first; nothing waits on this.
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.check(app)
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        self.task?.cancel()
        self.task = nil
    }

    /// Asks GitHub now. A check already under way is joined rather than repeated.
    func check(_ app: Application) async {
        guard self.isEnabled else { return }
        let client = app.client
        let logger = app.logger
        if let checking = self.checking {
            await checking.value
            return
        }
        let (repository, apiBase) = (self.repository, self.apiBase)
        let checking = Task {
            do {
                let release = try await Self.fetchLatest(repository: repository, apiBase: apiBase, client: client)
                self.finish(release: release, error: nil)
                if let data = try? AtticJSON.makeEncoder().encode(release) {
                    try? await app.setMarker(Self.marker, String(decoding: data, as: UTF8.self))
                }
            } catch {
                logger.notice("Couldn't check for a new Attic release: \(error)")
                self.finish(release: nil, error: String(describing: error))
            }
        }
        self.checking = checking
        await checking.value
    }

    private func finish(release: Release?, error: String?) {
        if let release { self.latest = release }
        self.lastError = error
        self.checkedAt = Date()
        self.checking = nil
    }

    /// For tests and the development seed.
    func setLatest(_ release: Release?) {
        self.latest = release
        self.checkedAt = Date()
    }

    struct GitHubRelease: Decodable {
        var tagName: String
        var htmlURL: URL?
        var publishedAt: Date?
        var body: String?
        var draft: Bool?
        var prerelease: Bool?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case body, draft, prerelease
        }
    }

    struct CheckFailure: Error, CustomStringConvertible {
        var description: String
    }

    static func fetchLatest(repository: String, apiBase: String = "https://api.github.com", client: any Client) async throws -> Release {
        var headers = HTTPHeaders()
        headers.add(name: .accept, value: "application/vnd.github+json")
        headers.add(name: .userAgent, value: "Attic-Server/\(AtticConfig.currentVersion)")
        headers.add(name: "X-GitHub-Api-Version", value: "2022-11-28")
        let response = try await client.get(URI(string: "\(apiBase)/repos/\(repository)/releases/latest"), headers: headers)
        guard response.status == .ok else {
            throw CheckFailure(description: "GitHub answered \(response.status.code) for \(repository)'s latest release")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let release = try response.content.decode(GitHubRelease.self, using: decoder)
        guard let version = ReleaseVersion(release.tagName) else {
            throw CheckFailure(description: "The latest release's tag, \(release.tagName), isn't a version")
        }
        return Release(version: version.description, url: release.htmlURL, publishedAt: release.publishedAt, notes: release.body)
    }
}

extension Application {
    private struct ServerUpdatesKey: StorageKey {
        typealias Value = ServerUpdates
    }

    var serverUpdates: ServerUpdates {
        if let updates = self.storage[ServerUpdatesKey.self] { return updates }
        let updates = ServerUpdates()
        self.storage[ServerUpdatesKey.self] = updates
        return updates
    }
}

/// Starts checking for releases once the server is up, and picks up how an update the
/// server handed to Docker went (the server that started it was stopped partway).
struct UpdatesLifecycle: LifecycleHandler {
    func didBootAsync(_ app: Application) async throws {
        guard !app.attic.isTesting else { return }
        await app.serverUpdates.start(app)
        Task {
            // The updater's container finishes only after this server answers its health
            // check, so wait a moment before reading how it went.
            try? await Task.sleep(for: .seconds(15))
            await app.dockerUpdater.collectFinishedRun(app)
        }
    }

    func shutdownAsync(_ app: Application) async {
        await app.serverUpdates.stop()
    }
}
