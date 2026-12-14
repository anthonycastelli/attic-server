import Foundation
import Vapor

/// What a file's page shows: a preview the browser can draw, and the file's details.
/// Used by the signed-in file page and by share links.
struct FilePreview: Encodable {
    /// image, video, audio, pdf, text or none. The page falls back to the placeholder
    /// when the browser can't draw the file after all (HEIC in Chrome, MKV, ...).
    var kind: String
    var name: String
    var ext: String
    var kindLabel: String
    var size: String
    var inlineHref: String?
    var downloadHref: String?
    /// Audio: where the player gets its waveform, next to the file's `view` address.
    var peaksHref: String?
    /// The file's size in bytes, so the player knows whether it may decode the file itself.
    var bytes: Int64
    var text: String?
    var textTruncated: Bool
    /// Markdown files: the rendered page, shown first, with the source a click away.
    var html: String?
    var details: [Detail]

    struct Detail: Encodable {
        var label: String
        var value: String
        var mono = false
        /// Filled in by the page once the browser has loaded the file: "dimensions" or "duration".
        var probe: String?
    }

    /// The most text shown in the page; longer files show the start and a note.
    static let textLimit = 256 * 1024

    static func make(
        name: String,
        size: Int64,
        createdAt: Date,
        modifiedAt: Date,
        contentHash: String?,
        path: String,
        inlineHref: String,
        downloadHref: String?,
        timeZone: String?,
        extra: [Detail] = [],
        compact: Bool = false,
    ) -> FilePreview {
        let ext = (name as NSString).pathExtension.lowercased()
        var kind: String
        switch FileType.of(name) {
        case .image: kind = "image"
        case .video: kind = "video"
        case .audio: kind = "audio"
        case .pdf: kind = "pdf"
        case .text: kind = "text"
        case .document, .archive: kind = "none"
        case nil: kind = "unknown"
        }

        var text: String?
        var truncated = false
        if kind == "text" || kind == "unknown" {
            if let (body, more) = Self.readText(path) {
                text = body
                truncated = more
                kind = "text"
            } else {
                kind = "none"
            }
        }

        var html: String?
        if kind == "text", text != nil, ["md", "markdown", "mdown", "mkd"].contains(ext), let text {
            kind = "markdown"
            html = MarkdownHTML.render(text)
        }

        var details = [
            Detail(label: "Kind", value: Web.kindDescription(name)),
            // Share links show the short size only; the owner's page adds the exact byte count.
            Detail(label: "Size", value: compact || size < 1024 ? Web.size(size) : "\(Web.size(size)) (\(size.formatted(.number)) bytes)"),
        ]
        if kind == "image" || kind == "video" { details.append(Detail(label: "Dimensions", value: "", probe: "dimensions")) }
        if kind == "audio" || kind == "video" { details.append(Detail(label: "Duration", value: "", probe: "duration")) }
        if kind == "text" || kind == "markdown", let text, !truncated {
            let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
            details.append(Detail(label: "Lines", value: lines.formatted(.number)))
        }
        details += [
            Detail(label: "Created", value: Web.date(createdAt, timeZone: timeZone)),
            Detail(label: "Modified", value: Web.date(modifiedAt, timeZone: timeZone)),
        ]
        // The media type and checksum are for the owner, not for whoever opens a link.
        if !compact {
            details.append(Detail(label: "Format", value: Self.mediaType(ext), mono: true))
            if let contentHash { details.append(Detail(label: "SHA-256", value: contentHash, mono: true)) }
        }
        details += extra

        return FilePreview(
            kind: kind,
            name: name,
            ext: ext.isEmpty ? "FILE" : String(ext.uppercased().prefix(4)),
            kindLabel: Web.kindDescription(name),
            size: Web.size(size),
            inlineHref: kind == "none" ? nil : inlineHref,
            downloadHref: downloadHref,
            peaksHref: kind == "audio" ? Self.peaksHref(inlineHref) : nil,
            bytes: size,
            text: text,
            textTruncated: truncated,
            html: html,
            details: details,
        )
    }

    /// `/view/<id>` → `/peaks/<id>`, and the same under a share link's `/files/<token>/`.
    static func peaksHref(_ inlineHref: String) -> String? {
        guard let range = inlineHref.range(of: "/view/", options: .backwards) else { return nil }
        return inlineHref.replacingCharacters(in: range, with: "/peaks/")
    }

    static func mediaType(_ ext: String) -> String {
        switch ext {
        case "md", "markdown", "mdown", "mkd": "text/markdown"
        case "heic": "image/heic"
        case "heif": "image/heif"
        case "mkv": "video/x-matroska"
        case "m4a": "audio/mp4"
        default: HTTPMediaType.fileExtension(ext)?.serialize() ?? "application/octet-stream"
        }
    }

    /// The start of a file as text, or nil when it looks binary.
    static func readText(_ path: String) -> (String, Bool)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: self.textLimit + 1) else { return ("", false) }
        if data.prefix(8192).contains(0) { return nil }
        let truncated = data.count > self.textLimit
        var body = data.prefix(self.textLimit)
        // Cut at the last line break so a long file doesn't end mid-line (or mid-character).
        if truncated, let end = body.lastIndex(of: UInt8(ascii: "\n")) { body = body[..<end] }
        guard let string = String(data: body, encoding: .utf8) ?? (truncated ? String(decoding: body, as: UTF8.self) : nil) else { return nil }
        return (string, truncated)
    }
}
