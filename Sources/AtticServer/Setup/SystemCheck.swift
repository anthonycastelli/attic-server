import Foundation
import Vapor

/// Step 02: what Attic can see about the machine it runs on, and whether it's fit to keep
/// a family's files.
struct SystemCheck: Sendable {
    enum Status: String, Encodable, Sendable {
        case pass
        case attention
        case fail
    }

    struct Check: Encodable, Sendable {
        var id: String
        var title: String
        var status: Status
        var meta: String
        var detail: String
        /// A command that fixes it, shown with a Copy button.
        var fix: String?
        var fixHelp: String?

        var icon: String {
            switch self.status {
            case .pass: "✓"
            case .attention: "!"
            case .fail: "×"
            }
        }
    }

    struct Report: Encodable, Sendable {
        var platform: String
        var platformDetail: String
        var checks: [Check]
        var passed: Int
        var attention: Int
        var failed: Int
        var summary: String
        var canContinue: Bool
    }

    static let minimumWatches = 524_288
    static let minimumFreeBytes: Int64 = 10 * 1_000_000_000

    static func run(config: AtticConfig, helpers: [String: HelperState]) -> Report {
        var checks: [Check] = []

        // The data folder must be writable, keep extended attributes, and have room.
        let probe = config.dataPath + "/.attic-write-test"
        let writable = FileManager.default.createFile(atPath: probe, contents: Data("ok".utf8))
        try? FileManager.default.removeItem(atPath: probe)
        checks.append(Check(
            id: "data", title: "Files folder", status: writable ? .pass : .fail,
            meta: config.dataDisplayPath,
            detail: writable
                ? "Everyone's files live here as ordinary files. Attic can write to it."
                : "Attic can't write here. Check the folder's owner matches ATTIC_UID and ATTIC_GID in the compose file.",
        ))

        let systemProbe = config.systemPath + "/.attic-write-test"
        let systemWritable = FileManager.default.createFile(atPath: systemProbe, contents: Data("ok".utf8))
        try? FileManager.default.removeItem(atPath: systemProbe)
        checks.append(Check(
            id: "system", title: "System folder", status: systemWritable ? .pass : .fail,
            meta: config.systemDisplayPath,
            detail: systemWritable
                ? "The index, version history and backups live here. Attic can write to it."
                : "Attic can't write here. Check the folder's owner matches ATTIC_UID and ATTIC_GID in the compose file.",
        ))

        let xattrs = DiskIO.supportsExtendedAttributes(at: config.dataPath)
        checks.append(Check(
            id: "xattr", title: "File identity", status: xattrs ? .pass : .fail,
            meta: "Extended attributes",
            detail: xattrs
                ? "Attic can tag each file, so renames and moves made over SMB keep their history and links."
                : "This file system doesn't keep extended attributes. Use a Btrfs or ext4 volume.",
        ))

        if let volume = DiskIO.volume(config.dataPath) {
            let enough = volume.freeBytes >= self.minimumFreeBytes
            checks.append(Check(
                id: "space", title: "Free space", status: enough ? .pass : .attention,
                meta: "\(Web.size(volume.freeBytes)) free of \(Web.size(volume.totalBytes))",
                detail: enough ? "Plenty of room to start." : "Less than 10 GB is free. Attic works, but uploads will stop soon.",
            ))
        }

        #if os(Linux)
            let watches = (try? String(contentsOfFile: "/proc/sys/fs/inotify/max_user_watches", encoding: .utf8))
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
            let enoughWatches = watches >= self.minimumWatches
            checks.append(Check(
                id: "inotify", title: "Change watching", status: enoughWatches ? .pass : .attention,
                meta: "inotify max_user_watches = \(watches)",
                detail: enoughWatches
                    ? "Attic sees changes made over SMB right away."
                    : "Raise the limit so Attic notices changes made over SMB right away. Until then it rescans every 6 hours.",
                fix: enoughWatches ? nil : "sudo sysctl -w fs.inotify.max_user_watches=1048576",
                fixHelp: enoughWatches ? nil : "Run it over SSH on the NAS, then choose Check again. It lasts until the NAS restarts. To keep it, on Synology add a Triggered Task under Control Panel › Task Scheduler (user root, event Boot-up) with the same command without sudo.",
            ))
        #endif

        let missing = ["caddy", "cloudflared", "tailscaled"].filter { helpers[$0] == .unavailable }
        checks.append(Check(
            id: "helpers", title: "Built-in helpers", status: missing.isEmpty ? .pass : .attention,
            meta: "Caddy, cloudflared, Tailscale",
            detail: missing.isEmpty
                ? "HTTPS and remote access can be turned on from this wizard."
                : "Not in this build: \(missing.joined(separator: ", ")). Use the published image for HTTPS and remote access.",
        ))

        let info = ProcessInfo.processInfo
        let memory = Web.size(Int64(info.physicalMemory))
        #if arch(arm64)
            let arch = "arm64"
        #else
            let arch = "x86-64"
        #endif
        let passed = checks.count { $0.status == .pass }
        let attention = checks.count { $0.status == .attention }
        let failed = checks.count { $0.status == .fail }
        var summary = "Attic inspected your server. "
        if failed > 0 {
            summary += "\(failed) \(failed == 1 ? "check needs" : "checks need") fixing before you continue."
        } else if attention > 0 {
            summary += "\(passed) checks passed and \(attention) \(attention == 1 ? "needs" : "need") attention."
        } else {
            summary += "Every check passed."
        }
        return Report(
            platform: Self.platformName(),
            platformDetail: "\(arch) · \(info.activeProcessorCount) cores · \(memory) RAM",
            checks: checks,
            passed: passed,
            attention: attention,
            failed: failed,
            summary: summary,
            canContinue: failed == 0,
        )
    }

    /// The NAS model when Synology or UGREEN says so, otherwise the OS.
    static func platformName() -> String {
        for path in ["/host/etc/synoinfo.conf", "/etc/synoinfo.conf"] {
            if let text = try? String(contentsOfFile: path, encoding: .utf8),
               let line = text.split(separator: "\n").first(where: { $0.hasPrefix("upnpmodelname=") })
            {
                return "Synology " + line.dropFirst("upnpmodelname=".count).replacingOccurrences(of: "\"", with: "")
            }
        }
        return ProcessInfo.processInfo.operatingSystemVersionString
    }
}
