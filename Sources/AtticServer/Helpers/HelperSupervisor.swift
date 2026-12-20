import Foundation
import Logging

/// One helper process: Caddy, cloudflared or Tailscale.
public struct HelperSpec: Sendable, Equatable {
    public var name: String
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String] = [:]

    public init(name: String, executable: String, arguments: [String], environment: [String: String] = [:]) {
        self.name = name
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}

public enum HelperState: String, Sendable {
    case off
    case starting
    case running
    case restarting
    /// The binary isn't in the image (or this is a dev build).
    case unavailable
    case failed
}

/// Starts, stops and restarts the helper processes that ship in the image, so the wizard
/// can switch on HTTPS, Tailscale and Cloudflare without access to the Docker socket.
public actor HelperSupervisor {
    private struct Running {
        var spec: HelperSpec
        var process: Process?
        var state: HelperState
        var restarts: Int
        var lastExit: Int32?
    }

    private var helpers: [String: Running] = [:]
    private let logger: Logger
    private let logDirectory: String
    private let enabled: Bool

    public init(logDirectory: String, enabled: Bool, logger: Logger) {
        self.logDirectory = logDirectory
        self.enabled = enabled
        self.logger = logger
    }

    /// Starts the helper, or restarts it if its spec changed. Same spec: nothing happens.
    public func ensure(_ spec: HelperSpec) {
        if let running = self.helpers[spec.name], running.spec == spec,
           running.state == .running || running.state == .starting
        {
            return
        }
        self.stop(spec.name)
        guard self.enabled else {
            self.helpers[spec.name] = Running(spec: spec, process: nil, state: .unavailable, restarts: 0)
            return
        }
        guard FileManager.default.isExecutableFile(atPath: spec.executable) else {
            self.logger.warning("Helper \(spec.name) is not installed at \(spec.executable)")
            self.helpers[spec.name] = Running(spec: spec, process: nil, state: .unavailable, restarts: 0)
            return
        }
        self.helpers[spec.name] = Running(spec: spec, process: nil, state: .starting, restarts: 0)
        self.launch(spec.name)
    }

    public func stop(_ name: String) {
        guard let running = self.helpers[name] else { return }
        self.helpers[name]?.state = .off
        if let process = running.process, process.isRunning {
            process.terminate()
        }
        self.helpers[name] = nil
    }

    public func stopAll() {
        for name in self.helpers.keys {
            self.stop(name)
        }
    }

    public func states() -> [String: HelperState] {
        self.helpers.mapValues(\.state)
    }

    private func launch(_ name: String) {
        guard let running = self.helpers[name] else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: running.spec.executable)
        process.arguments = running.spec.arguments
        var environment = ProcessInfo.processInfo.environment
        environment.merge(running.spec.environment) { _, new in new }
        process.environment = environment
        let logPath = self.logDirectory + "/\(name).log"
        _ = FileManager.default.createFile(atPath: logPath, contents: nil)
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            process.standardOutput = handle
            process.standardError = handle
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { await self?.exited(name, process: process, status: status) }
        }
        do {
            try process.run()
            self.helpers[name]?.process = process
            self.helpers[name]?.state = .running
            self.logger.info("Started helper \(name)")
        } catch {
            self.logger.error("Could not start helper \(name): \(error)")
            self.helpers[name]?.state = .failed
        }
    }

    private func exited(_ name: String, process: Process, status: Int32) async {
        // Ignore a process we replaced or stopped on purpose.
        guard let running = self.helpers[name], running.process === process, running.state != .off else { return }
        self.helpers[name]?.lastExit = status
        self.helpers[name]?.restarts += 1
        let restarts = running.restarts + 1
        self.helpers[name]?.state = .restarting
        self.logger.warning("Helper \(name) exited with \(status); restart \(restarts)")
        // Back off: 1 s, 2 s, 4 s … capped at a minute.
        let delay = min(60.0, pow(2.0, Double(min(restarts, 6) - 1)))
        try? await Task.sleep(for: .seconds(delay))
        guard self.helpers[name]?.state == .restarting else { return }
        self.launch(name)
    }
}
