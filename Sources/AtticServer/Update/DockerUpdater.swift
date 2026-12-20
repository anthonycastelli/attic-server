import AsyncHTTPClient
import AtticAPI
import Foundation
import NIOCore
import Vapor

/// Installs a new release from inside the running server, through Docker's socket.
///
/// Attic can't replace its own container, since stopping it stops the server, so it starts
/// a short-lived helper container, `attic-updater`, from its own image and runs
/// `deploy/upgrade.sh` there, exactly as an admin would over SSH: pull the new image, stop
/// Attic, back up `.attic`, recreate the container with the same settings on the new image,
/// wait for it to report healthy, and roll back if it doesn't. The helper sees the same
/// host folders as Attic, at the same paths, because `upgrade.sh` works with host paths.
///
/// It needs Docker's socket mounted into Attic's container (`/var/run/docker.sock`), which
/// gives Attic full control of Docker on the NAS. That's opt-in: without the socket the
/// Update page shows the command to run instead.
///
/// The server that started the update is stopped partway, so how it went is read by the
/// next server to start (the new version, or the old one after a rollback) from the
/// helper's log and exit code, then kept as a marker and the helper removed.
actor DockerUpdater {
    static let helperName = "attic-updater"
    static let scriptPath = "/opt/attic/upgrade.sh"
    static let lastRunMarker = "update.last-run"
    static let label = "com.attic.updater"

    let socketPath: String

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let path = environment["ATTIC_DOCKER_SOCKET"]?.trimmingCharacters(in: .whitespaces) ?? ""
        self.socketPath = path.isEmpty ? "/var/run/docker.sock" : path
    }

    // MARK: State

    /// Whether this server can install updates itself, and if not, why.
    struct Availability: Codable, Sendable {
        var available: Bool
        /// Why not, for the page: missing socket, no permission, not a release image...
        var reason: String?
        /// `socket` when sharing Docker's socket would turn it on.
        var fix: String?
        var containerName: String?
        var image: String?
    }

    /// An update this server started, or the last one, as the next server found it.
    struct Run: Codable, Sendable {
        /// `installing`, `succeeded` or `failed`.
        var state: String
        var from: String?
        var to: String?
        var startedAt: Date?
        var finishedAt: Date?
        /// The last lines `upgrade.sh` printed.
        var log: String?
    }

    func availability(_ app: Application) async -> Availability {
        if app.attic.isDevelopment || app.attic.isTesting {
            return Availability(available: false, reason: "The development server can't update itself.")
        }
        guard SetupLifecycle.isInContainer else {
            return Availability(available: false, reason: "Attic isn't running in a Docker container here, so it can't replace itself.")
        }
        guard FileManager.default.fileExists(atPath: self.socketPath) else {
            return Availability(available: false, reason: "Docker's socket isn't shared with Attic's container.", fix: "socket")
        }
        guard FileManager.default.isReadableFile(atPath: self.socketPath), FileManager.default.isWritableFile(atPath: self.socketPath) else {
            return Availability(
                available: false,
                reason: "Attic can't use Docker's socket. Restart Attic's container so it picks up the socket's permissions.",
                fix: "socket",
            )
        }
        do {
            let me = try await self.ownContainer(app)
            guard Self.repository(of: me.config.image) != nil else {
                return Availability(available: false, reason: "This container wasn't started from a released Attic image (\(me.config.image)).")
            }
            return Availability(available: true, containerName: me.name, image: me.config.image)
        } catch {
            return Availability(available: false, reason: "Couldn't find Attic's own container through Docker: \(error)")
        }
    }

    /// The update in progress, or the last one.
    func run(_ app: Application) async -> Run? {
        if FileManager.default.fileExists(atPath: self.socketPath),
           let helper = try? await self.inspect(Self.helperName, app),
           helper.state.running
        {
            return Run(
                state: "installing",
                from: helper.config.labels?["\(Self.label).from"],
                to: helper.config.labels?["\(Self.label).to"],
                startedAt: helper.state.startedAt.flatMap(Self.parseDate),
                log: try? await self.logs(Self.helperName, app),
            )
        }
        guard var run = await self.savedRun(app) else { return nil }
        guard run.state == "installing" else { return run }
        // The server that started it saved "installing" and was stopped. The helper has
        // finished since (it isn't running), so read how it went now rather than waiting
        // for the check after start-up.
        await self.collectFinishedRun(app)
        if let collected = await self.savedRun(app), collected.state != "installing" { return collected }
        // No helper left to ask: judge by the version this server is.
        run.state = run.to == app.attic.version ? "succeeded" : "failed"
        return run
    }

    private func savedRun(_ app: Application) async -> Run? {
        guard let saved = try? await app.marker(Self.lastRunMarker), let data = saved.data(using: .utf8) else { return nil }
        return try? AtticJSON.makeDecoder().decode(Run.self, from: data)
    }

    // MARK: Installing

    /// Starts the helper that installs `version`. Returns once it's running; this server
    /// is stopped by it a little later.
    func install(version: String, app: Application) async throws {
        let availability = await self.availability(app)
        guard availability.available else {
            throw AtticError(.badRequest, availability.reason ?? "This server can't update itself.")
        }
        guard let target = ReleaseVersion(version), target.preRelease == nil, target.numbers.count == 3 else {
            throw AtticError(.badRequest, "\(version) isn't a release version.")
        }
        let me = try await self.ownContainer(app)

        // One at a time. A finished helper from an earlier try is read, then removed.
        if let helper = try? await self.inspect(Self.helperName, app) {
            if helper.state.running { throw AtticError(.badRequest, "An update is already being installed.") }
            await self.collectFinishedRun(app)
        }

        // The helper sees every host folder Attic does, at its host path, plus the socket.
        var binds: [String] = []
        for mount in me.mounts where mount.type == "bind" || mount.type == "volume" {
            guard !mount.source.isEmpty else { continue }
            if mount.destination == self.socketPath {
                binds.append("\(mount.source):/var/run/docker.sock")
            } else {
                binds.append("\(mount.source):\(mount.source)")
            }
        }
        guard binds.contains(where: { $0.hasSuffix(":/var/run/docker.sock") }) else {
            throw AtticError(.badRequest, "Docker's socket is shared with Attic in a way the updater can't follow. Mount it at /var/run/docker.sock.")
        }
        let isHostNetwork = me.hostConfig.networkMode == "host"
        let from = app.attic.version
        let labels = [
            Self.label: "1",
            "\(Self.label).from": from,
            "\(Self.label).to": target.description,
            "\(Self.label).image": me.image,
        ]
        func body(withRegistryLogin: Bool) -> CreateContainer {
            CreateContainer(
                image: me.image,
                entrypoint: ["/bin/sh", Self.scriptPath],
                cmd: ["--name", me.name, target.description],
                env: ["HOME=/root", "DOCKER_CONFIG=/root/.docker"],
                user: "0:0",
                tty: true,
                labels: labels,
                hostConfig: .init(
                    binds: binds,
                    networkMode: isHostNetwork ? "host" : nil,
                    restartPolicy: .init(name: "no"),
                    // `docker login ghcr.io` on the NAS keeps its credentials here, for a
                    // private image. Read-only, and only when the folder exists.
                    mounts: withRegistryLogin ? [.init(type: "bind", source: "/root/.docker", target: "/root/.docker", readOnly: true)] : nil,
                ),
            )
        }
        var created = try await self.send(.POST, "/containers/create?name=\(Self.helperName)", json: body(withRegistryLogin: true), app)
        if created.status == .badRequest || created.status == .internalServerError {
            // No /root/.docker on the NAS: a public image needs no login.
            created = try await self.send(.POST, "/containers/create?name=\(Self.helperName)", json: body(withRegistryLogin: false), app)
        }
        guard created.status == .created else {
            throw AtticError(.internalError, "Docker couldn't create the updater: \(Self.message(created.body))")
        }
        let started = try await self.send(.POST, "/containers/\(Self.helperName)/start", app)
        guard started.status == .noContent || started.status == .notModified else {
            _ = try? await self.send(.DELETE, "/containers/\(Self.helperName)?force=true", app)
            throw AtticError(.internalError, "Docker couldn't start the updater: \(Self.message(started.body))")
        }
        app.logger.notice("Updating Attic from \(from) to \(target) through the \(Self.helperName) container")
        let run = Run(state: "installing", from: from, to: target.description, startedAt: Date())
        try? await app.setMarker(Self.lastRunMarker, String(decoding: AtticJSON.makeEncoder().encode(run), as: UTF8.self))
    }

    /// Reads how a finished helper went, keeps it as the last run, removes the helper, and
    /// removes the image it ran from when that's an older Attic nothing uses any more.
    func collectFinishedRun(_ app: Application) async {
        guard FileManager.default.fileExists(atPath: self.socketPath),
              let helper = try? await self.inspect(Self.helperName, app),
              helper.config.labels?[Self.label] == "1", !helper.state.running
        else { return }
        let log = try? await self.logs(Self.helperName, app)
        let succeeded = helper.state.exitCode == 0
        let run = Run(
            state: succeeded ? "succeeded" : "failed",
            from: helper.config.labels?["\(Self.label).from"],
            to: helper.config.labels?["\(Self.label).to"],
            startedAt: helper.state.startedAt.flatMap(Self.parseDate),
            finishedAt: helper.state.finishedAt.flatMap(Self.parseDate),
            log: log,
        )
        if let data = try? AtticJSON.makeEncoder().encode(run) {
            try? await app.setMarker(Self.lastRunMarker, String(decoding: data, as: UTF8.self))
        }
        app.logger.notice("The update from \(run.from ?? "?") to \(run.to ?? "?") \(succeeded ? "succeeded" : "failed")")
        _ = try? await self.send(.DELETE, "/containers/\(Self.helperName)", app)

        // upgrade.sh keeps the image the helper ran from, since the helper was using it.
        if succeeded, let me = try? await self.ownContainer(app), helper.image != me.image,
           let users = try? await self.send(.GET, "/containers/json?all=true&filters=" + Self.query(#"{"ancestor":["\#(helper.image)"]}"#), app),
           (try? JSONDecoder().decode([ContainerSummary].self, from: users.body))?.isEmpty == true
        {
            _ = try? await self.send(.DELETE, "/images/\(helper.image)?force=true", app)
        }
    }

    // MARK: Docker's API

    struct ContainerInfo: Decodable {
        var id: String
        var name: String
        /// The image's ID.
        var image: String
        var config: Config
        var hostConfig: HostConfig
        var mounts: [Mount]
        var state: State

        struct Config: Decodable {
            /// The reference it was created from, like `ghcr.io/anthonycastelli/attic:latest`.
            var image: String
            var labels: [String: String]?
            enum CodingKeys: String, CodingKey { case image = "Image", labels = "Labels" }
        }

        struct HostConfig: Decodable {
            var networkMode: String?
            enum CodingKeys: String, CodingKey { case networkMode = "NetworkMode" }
        }

        struct Mount: Decodable {
            var type: String
            var source: String
            var destination: String
            enum CodingKeys: String, CodingKey { case type = "Type", source = "Source", destination = "Destination" }
        }

        struct State: Decodable {
            var running: Bool
            var exitCode: Int
            var startedAt: String?
            var finishedAt: String?
            enum CodingKeys: String, CodingKey {
                case running = "Running", exitCode = "ExitCode", startedAt = "StartedAt", finishedAt = "FinishedAt"
            }
        }

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", image = "Image", config = "Config", hostConfig = "HostConfig", mounts = "Mounts", state = "State"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try container.decode(String.self, forKey: .id)
            self.name = try container.decode(String.self, forKey: .name).trimmingPrefix("/").description
            self.image = try container.decode(String.self, forKey: .image)
            self.config = try container.decode(Config.self, forKey: .config)
            self.hostConfig = try container.decode(HostConfig.self, forKey: .hostConfig)
            self.mounts = try container.decodeIfPresent([Mount].self, forKey: .mounts) ?? []
            self.state = try container.decode(State.self, forKey: .state)
        }
    }

    struct ContainerSummary: Decodable {
        var id: String
        enum CodingKeys: String, CodingKey { case id = "Id" }
    }

    struct CreateContainer: Encodable {
        var image: String
        var entrypoint: [String]
        var cmd: [String]
        var env: [String]
        var user: String
        var tty: Bool
        var labels: [String: String]
        var hostConfig: HostConfig

        struct HostConfig: Encodable {
            var binds: [String]
            var networkMode: String?
            var restartPolicy: RestartPolicy
            var mounts: [Mount]?
            enum CodingKeys: String, CodingKey { case binds = "Binds", networkMode = "NetworkMode", restartPolicy = "RestartPolicy", mounts = "Mounts" }
        }

        struct RestartPolicy: Encodable {
            var name: String
            enum CodingKeys: String, CodingKey { case name = "Name" }
        }

        struct Mount: Encodable {
            var type: String
            var source: String
            var target: String
            var readOnly: Bool
            enum CodingKeys: String, CodingKey { case type = "Type", source = "Source", target = "Target", readOnly = "ReadOnly" }
        }

        enum CodingKeys: String, CodingKey {
            case image = "Image", entrypoint = "Entrypoint", cmd = "Cmd", env = "Env", user = "User", tty = "Tty"
            case labels = "Labels", hostConfig = "HostConfig"
        }
    }

    struct Answer {
        var status: HTTPResponseStatus
        var body: Data
    }

    /// One call to Docker's API over its Unix socket.
    func send(_ method: HTTPMethod, _ path: String, json: (any Encodable)? = nil, _ app: Application) async throws -> Answer {
        let socket = self.socketPath.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? self.socketPath
        var request = HTTPClientRequest(url: "http+unix://\(socket)\(path)")
        request.method = method
        // AsyncHTTPClient sends no Host header over a Unix socket, and Docker's own server
        // answers a request without one with 400 (Docker Desktop and OrbStack let it pass).
        // Docker's CLI sends a placeholder host too.
        request.headers.replaceOrAdd(name: "Host", value: "localhost")
        if let json {
            request.headers.add(name: "Content-Type", value: "application/json")
            request.body = .bytes(ByteBuffer(data: try JSONEncoder().encode(json)))
        }
        let response = try await app.http.client.shared.execute(request, timeout: .seconds(30))
        var buffer = try await response.body.collect(upTo: 4 << 20)
        let data = buffer.readData(length: buffer.readableBytes) ?? Data()
        return Answer(status: response.status, body: data)
    }

    func inspect(_ container: String, _ app: Application) async throws -> ContainerInfo {
        let answer = try await self.send(.GET, "/containers/\(container)/json", app)
        guard answer.status == .ok else {
            if answer.status == .notFound {
                throw AtticError(.notFound, "Docker has no container \(container).")
            }
            throw AtticError(.internalError, "Docker couldn't look up container \(container) (\(answer.status.code)): \(Self.message(answer.body))")
        }
        return try JSONDecoder().decode(ContainerInfo.self, from: answer.body)
    }

    /// Attic's own container: the one whose files back this process's /etc/hostname, which
    /// works with host networking too, where the hostname is the NAS's. Else by the name
    /// in `ATTIC_CONTAINER_NAME`, else `attic`.
    func ownContainer(_ app: Application) async throws -> ContainerInfo {
        if let id = Self.ownContainerID(), let me = try? await self.inspect(id, app) { return me }
        let name = ProcessInfo.processInfo.environment["ATTIC_CONTAINER_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? "attic"
        return try await self.inspect(name, app)
    }

    static func ownContainerID(mountInfo: String? = try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8)) -> String? {
        guard let mountInfo else { return nil }
        for line in mountInfo.split(separator: "\n") {
            guard let range = line.range(of: "/containers/") else { continue }
            let id = line[range.upperBound...].prefix { $0 != "/" }
            if id.count == 64, id.allSatisfy(\.isHexDigit) { return String(id) }
        }
        return nil
    }

    /// The last lines the helper printed (it runs with a terminal, so the log is plain text).
    func logs(_ container: String, _ app: Application) async throws -> String {
        let answer = try await self.send(.GET, "/containers/\(container)/logs?stdout=true&stderr=true&tail=300", app)
        guard answer.status == .ok else { return "" }
        return String(decoding: answer.body, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// `ghcr.io/anthonycastelli/attic` from `ghcr.io/anthonycastelli/attic:latest`, or nil
    /// for an image ID or a local build with no registry.
    static func repository(of reference: String) -> String? {
        var repo = reference
        if let at = repo.firstIndex(of: "@") { repo = String(repo[..<at]) }
        if let slash = repo.lastIndex(of: "/"), let colon = repo[slash...].lastIndex(of: ":") {
            repo = String(repo[..<colon])
        } else if !repo.contains("/") {
            return nil
        }
        guard !repo.hasPrefix("sha256:"), repo.contains("/") else { return nil }
        return repo
    }

    static func message(_ body: Data) -> String {
        struct Message: Decodable { var message: String }
        return (try? JSONDecoder().decode(Message.self, from: body).message) ?? String(decoding: body.prefix(300), as: UTF8.self)
    }

    static func query(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }

    static func parseDate(_ text: String) -> Date? {
        // Docker's times have nanoseconds, which ISO8601DateFormatter doesn't read.
        guard !text.hasPrefix("0001-") else { return nil }
        var trimmed = text
        if let dot = text.firstIndex(of: ".") {
            let zone = text[dot...].firstIndex { $0 == "Z" || $0 == "+" || $0 == "-" }
            trimmed = String(text[..<dot]) + (zone.map { String(text[$0...]) } ?? "Z")
        }
        return ISO8601DateFormatter().date(from: trimmed)
    }
}

extension Application {
    private struct DockerUpdaterKey: StorageKey {
        typealias Value = DockerUpdater
    }

    var dockerUpdater: DockerUpdater {
        if let updater = self.storage[DockerUpdaterKey.self] { return updater }
        let updater = DockerUpdater()
        self.storage[DockerUpdaterKey.self] = updater
        return updater
    }
}
