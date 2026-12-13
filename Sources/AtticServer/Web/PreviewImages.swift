import AtticAPI
import Crypto
import Foundation
import NIOConcurrencyHelpers
import Vapor
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The tools that draw link pictures. The image ships `vips` (with HEIC, AVIF and PDF
/// support) and `ffmpeg`; a server without them still answers with the generic card.
struct PreviewTools: Sendable {
    var vips: String?
    var ffmpeg: String?

    static let none = PreviewTools(vips: nil, ffmpeg: nil)

    static func find() -> PreviewTools {
        PreviewTools(vips: self.locate("vips"), ffmpeg: self.locate("ffmpeg"))
    }

    static func locate(_ tool: String) -> String? {
        ["/usr/bin", "/usr/local/bin", "/opt/homebrew/bin"]
            .map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Runs a tool directly, never through a shell, and kills it if it takes too long.
enum Subprocess {
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String] = [:],
        timeout: Duration = .seconds(20),
    ) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ["PATH": "/usr/bin:/bin:/usr/local/bin", "LANG": "C.UTF-8"]
        env.merge(environment) { $1 }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = NIOLockedValueBox(false)
        let succeeded: Bool = await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                finished.withLockedValue { $0 = true }
                continuation.resume(returning: process.terminationReason == .exit && process.terminationStatus == 0)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: false)
                return
            }
            let pid = process.processIdentifier
            Task {
                try? await Task.sleep(for: timeout)
                if !finished.withLockedValue({ $0 }) { kill(pid, SIGKILL) }
            }
        }
        return succeeded
    }
}

/// The pictures share links show in iMessage and other apps: about 1200×630 JPEGs, made
/// once per item and version and kept in `<system>/previews`.
actor PreviewImages {
    /// Bump to redraw every cached picture.
    static let version = "1"
    /// Bigger files aren't opened; they get the card.
    static let imageLimit: Int64 = 256 << 20
    static let pdfLimit: Int64 = 512 << 20
    static let outputLimit = 8 << 20

    let folder: String
    let resources: String
    let tools: PreviewTools
    private var inFlight: [String: Task<String?, Never>] = [:]

    init(folder: String, resources: String, tools: PreviewTools) {
        self.folder = folder
        self.resources = resources
        self.tools = tools
    }

    /// What to draw a picture of.
    struct Subject: Sendable {
        var itemID: UUID
        var name: String
        var kind: ItemKind
        var size: Int64
        var modifiedAt: Date
        var contentHash: String?
        /// The file on disk; nil for a folder.
        var path: String?
        var childCount: Int?
        var serverName: String
    }

    /// The bundled card, for when nothing can be drawn at all.
    var fallback: String { self.resources + "Public/link-card.jpg" }

    /// A picture of the item: drawn from it when the tools can, else a card.
    func image(for subject: Subject) async -> String {
        let key = Self.key([
            Self.version, subject.name, subject.kind.rawValue, String(subject.size),
            String(subject.modifiedAt.timeIntervalSince1970), subject.contentHash ?? "",
            String(subject.childCount ?? -1), subject.serverName,
        ])
        let prefix = subject.itemID.uuidString.lowercased()
        let path = await self.cached("\(prefix)-\(key).jpg", prefix: prefix) { work in
            await self.render(subject, work: work)
        }
        return path ?? self.fallback
    }

    /// The card for a private link, which says nothing about what it shares, nor which
    /// server it's on. It's also the bundled `link-card.jpg`.
    static let privateContent = PreviewCard.Content(
        name: "Open the link to see what’s inside", label: "Private link", footer: "Shared with Attic", icon: "lock",
    )

    func privateCard() async -> String {
        let key = Self.key([Self.version, "private"])
        let path = await self.cached("private-\(key).jpg", prefix: "private") { work in
            await self.card(Self.privateContent, work: work)
        }
        return path ?? self.fallback
    }

    static func key(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
            .prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// The cached file, drawing it first if needed. Two requests for the same picture
    /// share one drawing; older versions of it are removed.
    private func cached(_ file: String, prefix: String, draw: @escaping @Sendable (String) async -> String?) async -> String? {
        let target = "\(self.folder)/\(file)"
        if FileManager.default.fileExists(atPath: target) { return target }
        if let task = self.inFlight[file] { return await task.value }
        let folder = self.folder
        let task = Task<String?, Never> {
            let work = "\(folder)/.work-\(UUID().uuidString)"
            do {
                try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
            } catch { return nil }
            defer { try? FileManager.default.removeItem(atPath: work) }
            guard let drawn = await draw(work), Self.isJPEG(drawn) else { return nil }
            for old in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                where old.hasPrefix(prefix + "-") && old != file {
                try? FileManager.default.removeItem(atPath: "\(folder)/\(old)")
            }
            guard (try? FileManager.default.moveItem(atPath: drawn, toPath: target)) != nil
                || FileManager.default.fileExists(atPath: target) else { return nil }
            return target
        }
        self.inFlight[file] = task
        let result = await task.value
        self.inFlight[file] = nil
        return result
    }

    /// A JPEG of a sensible size.
    static func isJPEG(_ path: String) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? Int, size > 0, size <= self.outputLimit,
              let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 3)) == Data([0xFF, 0xD8, 0xFF])
    }

    // MARK: Drawing

    private func render(_ subject: Subject, work: String) async -> String? {
        let label = LinkPreview.description(kind: subject.kind, name: subject.name, size: subject.size, childCount: subject.childCount)
        let card = PreviewCard.Content(
            name: subject.name,
            label: label,
            footer: "Shared from \(subject.serverName)",
            icon: Web.icon(subject.kind, name: subject.name),
        )
        guard subject.kind == .file, let path = subject.path else { return await self.card(card, work: work) }

        // The tools see the file under a plain name of ours, so nothing in its real name
        // can read as an option, a vips "[...]" suffix or an ffmpeg protocol.
        let input = "\(work)/input"
        guard (try? FileManager.default.createSymbolicLink(atPath: input, withDestinationPath: path)) != nil else {
            return await self.card(card, work: work)
        }
        let output = "\(work)/out.jpg"
        let ext = (subject.name as NSString).pathExtension.lowercased()
        switch FileType.of(subject.name) {
        case .image where ext != "svg" && subject.size <= Self.imageLimit:
            if await self.photo(input, output: output) { return output }
        case .video:
            if await self.frame(input, work: work), await self.photo("\(work)/frame.jpg", output: output) {
                return output
            }
        case .audio:
            if let art = await self.coverArt(input, work: work) {
                var withArt = card
                withArt.art = art
                if let drawn = await self.card(withArt, work: work) { return drawn }
            }
        case .pdf where subject.size <= Self.pdfLimit && Self.startsWith(path, "%PDF"):
            if let page = await self.small(input, work: work, trustPDF: true) {
                var withPage = card
                withPage.art = page
                if let drawn = await self.card(withPage, work: work) { return drawn }
            }
        default:
            break
        }
        return await self.card(card, work: work)
    }

    /// vips settings for every run: few threads so the NAS stays responsive, and a cache
    /// folder fontconfig can write to.
    private func vipsEnvironment(blockUntrusted: Bool) -> [String: String] {
        var env = ["VIPS_CONCURRENCY": "2", "XDG_CACHE_HOME": "\(self.folder)/.cache", "HOME": self.folder]
        // Loaders vips marks untrusted (SVG, PDF, ImageMagick, ...) can't open someone's
        // photo, whatever its name says it is.
        if blockUntrusted { env["VIPS_BLOCK_UNTRUSTED"] = "1" }
        return env
    }

    /// The longest side of a photo or video frame.
    static let photoLimit = 1200

    /// The whole picture in its own shape, like a tweet shows it: at most 1200 pixels a
    /// side, never enlarged or cropped, turned upright, with its metadata dropped.
    private func photo(_ input: String, output: String) async -> Bool {
        guard let vips = self.tools.vips else { return false }
        return await Subprocess.run(vips, [
            "thumbnail", input, "\(output)[Q=82,strip]", String(Self.photoLimit),
            "--height", String(Self.photoLimit), "--size", "down",
        ], environment: self.vipsEnvironment(blockUntrusted: true))
            && Self.isJPEG(output)
    }

    /// Demuxers ffmpeg may use: plain media files, never playlists or lists of other files.
    static let ffmpegFormats = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,mp3,flac,ogg,wav,aiff,aac,image2,png_pipe,mjpeg"

    private func ffmpegArguments(_ input: String, seek: String?) -> [String] {
        ["-nostdin", "-hide_banner", "-loglevel", "error", "-y"]
            + (seek.map { ["-ss", $0] } ?? [])
            + ["-protocol_whitelist", "file", "-format_whitelist", Self.ffmpegFormats, "-i", input]
    }

    /// A frame a second in, or the first one for a shorter clip.
    private func frame(_ input: String, work: String) async -> Bool {
        guard let ffmpeg = self.tools.ffmpeg else { return false }
        let output = "\(work)/frame.jpg"
        for seek in ["1", nil] {
            let ok = await Subprocess.run(ffmpeg, self.ffmpegArguments(input, seek: seek) + [
                "-map", "0:v:0", "-frames:v", "1", "-vf", "scale='min(1920,iw)':-2", "-q:v", "3", output,
            ], timeout: .seconds(30))
            if ok, Self.isJPEG(output) { return true }
        }
        return false
    }

    /// The cover picture embedded in a song, made small.
    private func coverArt(_ input: String, work: String) async -> Data? {
        guard let ffmpeg = self.tools.ffmpeg else { return nil }
        let art = "\(work)/art.png"
        guard await Subprocess.run(ffmpeg, self.ffmpegArguments(input, seek: nil) + [
            "-map", "0:v:0", "-frames:v", "1", art,
        ]) else { return nil }
        return await self.small(art, work: work, trustPDF: false)
    }

    /// A picture (or a PDF's first page) at most 720 pixels a side, for the card's tile.
    private func small(_ input: String, work: String, trustPDF: Bool) async -> Data? {
        guard let vips = self.tools.vips else { return nil }
        let output = "\(work)/small.png"
        guard await Subprocess.run(vips, ["thumbnail", input, output, "720", "--height", "720"],
                                   environment: self.vipsEnvironment(blockUntrusted: !trustPDF), timeout: .seconds(30))
        else { return nil }
        return FileManager.default.contents(atPath: output)
    }

    /// The branded card, drawn from our own SVG.
    private func card(_ content: PreviewCard.Content, work: String) async -> String? {
        guard let vips = self.tools.vips else { return nil }
        let svg = "\(work)/card.svg"
        let output = "\(work)/card.jpg"
        guard FileManager.default.createFile(atPath: svg, contents: Data(PreviewCard.svg(content, resources: self.resources).utf8)),
              await Subprocess.run(vips, ["copy", svg, "\(output)[Q=85,strip]"], environment: self.vipsEnvironment(blockUntrusted: false)),
              Self.isJPEG(output)
        else { return nil }
        return output
    }

    /// A JPEG's width and height, from its frame header.
    static func size(ofJPEG path: String) -> (width: Int, height: Int)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256 * 1024) else { return nil }
        return self.size(ofJPEG: data)
    }

    static func size(ofJPEG data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        var index = 2
        while index + 9 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                return (Int(bytes[index + 7]) << 8 | Int(bytes[index + 8]), Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]))
            }
            index += 2 + length
        }
        return nil
    }

    /// The picture if it's ready within `deadline`; drawing carries on either way, so the
    /// picture is cached when the app asks for it.
    func image(for subject: Subject, within deadline: Duration) async -> String? {
        let drawing = Task { await self.image(for: subject) }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { await drawing.value }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    static func startsWith(_ path: String, _ magic: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1024))?.range(of: Data(magic.utf8)) != nil
    }
}

extension Application {
    private struct PreviewImagesKey: StorageKey {
        typealias Value = PreviewImages
    }

    /// Set up in `configure`; tests swap in one without tools.
    var previewImages: PreviewImages {
        get {
            guard let images = self.storage[PreviewImagesKey.self] else {
                fatalError("PreviewImages is set in configure(_:config:)")
            }
            return images
        }
        set { self.storage[PreviewImagesKey.self] = newValue }
    }
}
