import AtticAPI
import Foundation
import Vapor

/// Small JPEGs of photos, video frames, PDF first pages and song covers, for list rows,
/// grids and Finder icons. Drawn on first request with the same tools as link pictures,
/// kept in `<system>/thumbnails/<item>/<version>-<size>.jpg`, and dropped when the item's
/// content changes or it leaves the trash for good.
actor Thumbnails {
    /// Bigger files aren't opened.
    static let imageLimit: Int64 = 256 << 20
    static let pdfLimit: Int64 = 512 << 20

    let folder: String
    let tools: PreviewTools
    private var inFlight: [String: Task<String?, Never>] = [:]

    init(folder: String, tools: PreviewTools) {
        self.folder = folder
        self.tools = tools
    }

    /// Whether a file of this name could have a thumbnail at all, judged by its extension.
    static func canDraw(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        switch FileType.of(name) {
        case .image: return ext != "svg"
        case .video, .audio, .pdf: return true
        default: return false
        }
    }

    /// Whether this machine has vips, for pages deciding whether to ask for a thumbnail.
    static let toolsInstalled = PreviewTools.locate("vips") != nil

    /// Whether the tools to draw anything are installed.
    var isAvailable: Bool { self.tools.vips != nil }

    /// The thumbnail's path, drawing it first if needed; nil when there's nothing to draw.
    func thumbnail(itemID: UUID, name: String, fileSize: Int64, contentVersion: Int64, path: String, size: ThumbnailSize)
        async -> String?
    {
        guard self.isAvailable, Self.canDraw(name) else { return nil }
        let itemFolder = self.folder + "/" + itemID.uuidString.lowercased()
        let base = "\(contentVersion)-\(size.rawValue)"
        let target = itemFolder + "/" + base + ".jpg"
        let failed = itemFolder + "/" + base + ".none"
        if FileManager.default.fileExists(atPath: target) { return target }
        // A file that couldn't be drawn isn't tried again until its content changes.
        if FileManager.default.fileExists(atPath: failed) { return nil }
        if let task = self.inFlight[target] { return await task.value }

        let tools = self.tools
        let task = Task<String?, Never> {
            let work = itemFolder + "/.work-" + UUID().uuidString
            do {
                try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
            } catch { return nil }
            defer { try? FileManager.default.removeItem(atPath: work) }
            // Older versions of this item's pictures go.
            for old in (try? FileManager.default.contentsOfDirectory(atPath: itemFolder)) ?? []
                where !old.hasPrefix(".") && !old.hasPrefix("\(contentVersion)-") {
                try? FileManager.default.removeItem(atPath: itemFolder + "/" + old)
            }
            let drawn = await Self.draw(name: name, fileSize: fileSize, path: path, pixels: size.pixels, work: work, tools: tools)
            guard let drawn, PreviewImages.isJPEG(drawn), (try? FileManager.default.moveItem(atPath: drawn, toPath: target)) != nil
                || FileManager.default.fileExists(atPath: target)
            else {
                _ = FileManager.default.createFile(atPath: failed, contents: nil)
                return nil
            }
            return target
        }
        self.inFlight[target] = task
        let result = await task.value
        self.inFlight[target] = nil
        return result
    }

    /// Forgets every thumbnail of these items.
    nonisolated func remove(_ itemIDs: [UUID]) {
        for id in itemIDs {
            try? FileManager.default.removeItem(atPath: self.folder + "/" + id.uuidString.lowercased())
        }
    }

    // MARK: Drawing

    private static func draw(name: String, fileSize: Int64, path: String, pixels: Int, work: String, tools: PreviewTools) async -> String? {
        // The tools see the file under a plain name of ours, so nothing in its real name
        // can read as an option, a vips "[...]" suffix or an ffmpeg protocol.
        let input = work + "/input"
        guard (try? FileManager.default.createSymbolicLink(atPath: input, withDestinationPath: path)) != nil else { return nil }
        let output = work + "/out.jpg"
        switch FileType.of(name) {
        case .image where fileSize <= self.imageLimit:
            return await self.shrink(input, to: output, pixels: pixels, trustPDF: false, tools: tools) ? output : nil
        case .pdf where fileSize <= self.pdfLimit && PreviewImages.startsWith(path, "%PDF"):
            return await self.shrink(input, to: output, pixels: pixels, trustPDF: true, tools: tools) ? output : nil
        case .video:
            guard let frame = await self.frame(input, work: work, tools: tools) else { return nil }
            return await self.shrink(frame, to: output, pixels: pixels, trustPDF: false, tools: tools) ? output : nil
        case .audio:
            guard let art = await self.coverArt(input, work: work, tools: tools) else { return nil }
            return await self.shrink(art, to: output, pixels: pixels, trustPDF: false, tools: tools) ? output : nil
        default:
            return nil
        }
    }

    /// At most `pixels` a side, never enlarged, turned upright, metadata dropped.
    private static func shrink(_ input: String, to output: String, pixels: Int, trustPDF: Bool, tools: PreviewTools) async -> Bool {
        guard let vips = tools.vips else { return false }
        var env = ["VIPS_CONCURRENCY": "1", "HOME": NSTemporaryDirectory()]
        if !trustPDF { env["VIPS_BLOCK_UNTRUSTED"] = "1" }
        return await Subprocess.run(vips, [
            "thumbnail", input, "\(output)[Q=80,strip]", String(pixels),
            "--height", String(pixels), "--size", "down",
        ], environment: env, timeout: .seconds(30))
    }

    private static func ffmpegArguments(_ input: String, seek: String?) -> [String] {
        ["-nostdin", "-hide_banner", "-loglevel", "error", "-y"]
            + (seek.map { ["-ss", $0] } ?? [])
            + ["-protocol_whitelist", "file", "-format_whitelist", PreviewImages.ffmpegFormats, "-i", input]
    }

    /// A frame a second in, or the first one for a shorter clip.
    private static func frame(_ input: String, work: String, tools: PreviewTools) async -> String? {
        guard let ffmpeg = tools.ffmpeg else { return nil }
        let output = work + "/frame.jpg"
        for seek in ["1", nil] {
            let ok = await Subprocess.run(ffmpeg, self.ffmpegArguments(input, seek: seek) + [
                "-map", "0:v:0", "-frames:v", "1", "-vf", "scale='min(1280,iw)':-2", "-q:v", "3", output,
            ], timeout: .seconds(30))
            if ok, PreviewImages.isJPEG(output) { return output }
        }
        return nil
    }

    /// The cover picture embedded in a song.
    private static func coverArt(_ input: String, work: String, tools: PreviewTools) async -> String? {
        guard let ffmpeg = tools.ffmpeg else { return nil }
        let art = work + "/art.png"
        guard await Subprocess.run(ffmpeg, self.ffmpegArguments(input, seek: nil) + ["-map", "0:v:0", "-frames:v", "1", art])
        else { return nil }
        return art
    }
}

extension Application {
    private struct ThumbnailsKey: StorageKey {
        typealias Value = Thumbnails
    }

    /// Set up in `configure`; tests swap in one without tools.
    var thumbnails: Thumbnails {
        get {
            guard let thumbnails = self.storage[ThumbnailsKey.self] else {
                fatalError("Thumbnails is set in configure(_:config:)")
            }
            return thumbnails
        }
        set { self.storage[ThumbnailsKey.self] = newValue }
    }
}

extension Thumbnails {
    /// The thumbnail as a response, or 404. When the request names the item's current
    /// version (`?v=`), browsers and apps may keep it for good: a new version is a new address.
    static func response(for item: ItemRecord, req: Request) async throws -> Response {
        guard item.kind == .file else { throw Abort(.notFound) }
        let size = req.query[String.self, at: "size"].flatMap(ThumbnailSize.init(rawValue:)) ?? .small
        let path = try await req.store.path(of: item)
        let itemID = try item.requireID()
        guard let thumbnail = await req.application.thumbnails.thumbnail(
            itemID: itemID, name: item.name, fileSize: item.size, contentVersion: item.contentVersion, path: path, size: size,
        ) else { throw Abort(.notFound) }
        let response = try await req.fileio.asyncStreamFile(at: thumbnail, mediaType: .jpeg)
        response.headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        let pinned = req.query[Int64.self, at: "v"] == item.contentVersion
        response.headers.replaceOrAdd(name: .cacheControl, value: pinned ? "private, max-age=31536000, immutable" : "private, no-cache")
        return response
    }
}
