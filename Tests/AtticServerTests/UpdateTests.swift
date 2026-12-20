import AtticAPI
@testable import AtticServer
import Foundation
import NIOCore
import NIOPosix
import Testing
import VaporTesting

/// Update notices: the newest release reaches the apps and the web app, and Server › Update
/// installs only that release, only for admins, and only where Docker is shared.
struct UpdateTests {
    static let release = ServerUpdates.Release(version: "9.9.9", url: URL(string: "https://github.com/x/y/releases/tag/v9.9.9"),
                                               publishedAt: Date(), notes: "### Added\n\n- Things")

    @Test func serverInfoReportsTheNewestRelease() async throws {
        try await withTestApp { app in
            await app.serverUpdates.setLatest(Self.release)
            try await app.testing().test(.GET, Endpoint.serverInfo) { res in
                let info = try res.content.decode(ServerInfo.self)
                #expect(info.latestRelease?.version == "9.9.9")
                #expect(info.supports(.updates))
            }
        }
    }

    @Test func updatePageShowsTheReleaseAndWhyItCantInstall() async throws {
        try await withTestApp { app in
            await app.serverUpdates.setLatest(Self.release)
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let page = try await admin.get("update")
            #expect(page.status == .ok)
            #expect(page.object("latest")["version"] as? String == "9.9.9")
            #expect((page.object("latest")["notesHTML"] as? String)?.contains("<h3>Added</h3>") == true)
            #expect(page.object("installer")["available"] as? Bool == false)
            #expect((page["command"] as? String)?.contains("upgrade.sh") == true)
        }
    }

    @Test func installTakesOnlyTheNewestRelease() async throws {
        try await withTestApp { app in
            await app.serverUpdates.setLatest(Self.release)
            _ = try await TestClient.owner(app)
            let admin = try await AdminWeb.signIn(app)
            let other = try await admin.send(.POST, "update/install", ["version": "9.9.8"])
            #expect(other.status == .badRequest)
            // The newest one, but a test server (version "dev") isn't a release to update.
            let newest = try await admin.send(.POST, "update/install", ["version": "9.9.9"])
            #expect(newest.status == .badRequest)
            #expect(newest.reason.contains("already on dev"))
            #expect(try await app.marker(DockerUpdater.lastRunMarker) == nil)
        }
    }

    @Test func membersCantSeeOrInstallUpdates() async throws {
        try await withTestApp { app in
            await app.serverUpdates.setLatest(Self.release)
            _ = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "riley")
            let member = try await AdminWeb.signIn(app, username: "riley", password: "another good password")
            #expect(try await member.get("update").status == .forbidden)
            #expect(try await member.send(.POST, "update/install", ["version": "9.9.9"]).status == .forbidden)
        }
    }

    /// Docker's server answers an HTTP/1.1 request with no Host header with 400, and
    /// AsyncHTTPClient sends none over a Unix socket unless asked.
    @Test func talksToDockerWithAHostHeader() async throws {
        let path = "/tmp/attic-test-\(UUID().uuidString.prefix(8)).sock"
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in channel.pipeline.addHandler(StrictDockerSocket()) }
            .bind(unixDomainSocketPath: path, cleanupExistingSocketFile: true)
            .get()
        defer {
            server.close(promise: nil)
            try? FileManager.default.removeItem(atPath: path)
        }
        try await withTestApp { app in
            let docker = DockerUpdater(environment: ["ATTIC_DOCKER_SOCKET": path])
            let answer = try await docker.send(.GET, "/containers/attic/json", app)
            #expect(answer.status == .ok)
            await #expect(throws: AtticError.self) { _ = try await docker.inspect("missing", app) }
        }
    }

    @Test func findsItsOwnContainerFromMounts() {
        let id = String(repeating: "ab12", count: 16)
        let mountInfo = """
        612 597 0:52 / / rw,relatime - overlay overlay rw
        640 612 254:1 /docker/containers/\(id)/hostname /etc/hostname rw,relatime - ext4 /dev/vda1 rw
        """
        #expect(DockerUpdater.ownContainerID(mountInfo: mountInfo) == id)
        #expect(DockerUpdater.ownContainerID(mountInfo: "612 597 0:52 / / rw - overlay overlay rw") == nil)
    }

    @Test func readsTheImageRepository() {
        #expect(DockerUpdater.repository(of: "ghcr.io/anthonycastelli/attic:latest") == "ghcr.io/anthonycastelli/attic")
        #expect(DockerUpdater.repository(of: "localhost:5055/attic:0.9.0") == "localhost:5055/attic")
        #expect(DockerUpdater.repository(of: "ghcr.io/anthonycastelli/attic@sha256:abc") == "ghcr.io/anthonycastelli/attic")
        #expect(DockerUpdater.repository(of: "attic:dev") == nil)
        #expect(DockerUpdater.repository(of: "sha256:d1b54667a8e3") == nil)
    }

    @Test func readsDockersTimes() {
        #expect(DockerUpdater.parseDate("2026-12-20T14:25:06.123456789Z") != nil)
        #expect(DockerUpdater.parseDate("0001-01-01T00:00:00Z") == nil)
    }
}

/// Answers like Docker's own server: 400 without a Host header, else 200, or 404 for the
/// container called "missing".
private final class StrictDockerSocket: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    private var request = ""

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = Self.unwrapInboundIn(data)
        self.request += buffer.readString(length: buffer.readableBytes) ?? ""
        guard self.request.contains("\r\n\r\n") else { return }
        let lines = self.request.lowercased().split(separator: "\r\n")
        let response = if !lines.contains(where: { $0.hasPrefix("host:") }) {
            "HTTP/1.1 400 Bad Request: missing required Host header\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        } else if self.request.contains("/containers/missing/") {
            "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: 40\r\nConnection: close\r\n\r\n{\"message\":\"No such container: missing\"}"
        } else {
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
        }
        context.writeAndFlush(Self.wrapOutboundOut(ByteBuffer(string: response)), promise: nil)
        context.close(promise: nil)
    }
}
