import AtticAPI
import Fluent
import Foundation
import Vapor

/// Shared pieces of the web pages: who's signed in, formatting, and streaming files.
enum Web {
    struct ShellUser: Encodable {
        var displayName: String
        var usage: String
        /// The storage meter, against the quota or the server's disk, whichever is smaller.
        var hasMeter: Bool
        var storagePercent: Int
        /// `normal`, `warning` (80%), `critical` (95%) or `full`: the meter's color.
        var storageLevel: String
        /// "Almost full" or "Full" past 80%, so the meter's color isn't the only sign.
        var storageWarning: String?
        var isAdmin: Bool
        var initials: String
    }

    struct Crumb: Encodable {
        var id: UUID?
        var name: String
        var href: String?
    }

    static func shellUser(_ user: UserDTO) -> ShellUser {
        let used = self.size(user.usedBytes)
        let warning: String? = switch user.storageLevel {
        case .normal: nil
        case .warning, .critical: "Almost full"
        case .full: "Full"
        }
        let usage = user.storageTotalBytes.map { "\(used) of \(self.size($0))" } ?? "\(used) used"
        return ShellUser(
            displayName: user.displayName,
            usage: usage,
            hasMeter: user.storageFraction != nil,
            storagePercent: user.storageFraction.map { min(100, Int(($0 * 100).rounded())) } ?? 0,
            storageLevel: user.storageLevel.rawValue,
            storageWarning: warning,
            isAdmin: user.role.isAdmin,
            initials: self.initials(user.displayName),
        )
    }

    static func initials(_ name: String) -> String {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    static func size(_ bytes: Int64) -> String {
        // ByteCountFormatter says "Zero KB".
        bytes == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func date(_ date: Date, timeZone: String? = nil) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        if let timeZone, let zone = TimeZone(identifier: timeZone) { formatter.timeZone = zone }
        return formatter.string(from: date)
    }

    /// "just now", "5 minutes ago", "3 hours ago", "2 days ago", then the day.
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        func ago(_ number: Int, _ unit: String) -> String { "\(number) \(unit)\(number == 1 ? "" : "s") ago" }
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return ago(seconds / 60, "minute")
        case ..<86400: return ago(seconds / 3600, "hour")
        case ..<(7 * 86400): return ago(seconds / 86400, "day")
        default: return "on " + self.day(date)
        }
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// The name of the item's icon in /icons.svg.
    static func icon(_ kind: ItemKind, name: String) -> String {
        if kind == .folder { return "folder" }
        switch FileType.of(name) {
        case .image: return "image"
        case .video: return "video"
        case .audio: return "audio"
        case .pdf: return "pdf"
        case .text: return "text"
        case .archive: return "archive"
        case .document, nil: return "file"
        }
    }

    /// Images a browser can draw, so they can stand in as their own thumbnails.
    static func hasThumbnail(_ name: String) -> Bool {
        ["jpg", "jpeg", "png", "gif", "webp", "avif", "svg", "bmp"].contains((name as NSString).pathExtension.lowercased())
    }

    /// "PNG · 2 MB" for a file; "Folder" for a folder.
    static func meta(_ kind: ItemKind, name: String, size: Int64) -> String {
        if kind == .folder { return "Folder" }
        let ext = (name as NSString).pathExtension.uppercased()
        return ext.isEmpty ? self.size(size) : "\(ext) · \(self.size(size))"
    }

    static func kindDescription(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.uppercased()
        switch FileType.of(name) {
        case .image: return "\(ext) image"
        case .video: return "\(ext) video"
        case .audio: return "\(ext) audio"
        case .pdf: return "PDF document"
        case .text where ["MD", "MARKDOWN"].contains(ext): return "Markdown document"
        case .text: return ext == "TXT" ? "Plain text" : "\(ext) text"
        case .document: return "\(ext) document"
        case .archive: return "\(ext) archive"
        case nil: return ext.isEmpty ? "Document" : "\(ext) file"
        }
    }

    /// Whether the browser reached Attic over HTTPS: directly, or through Cloudflare or the
    /// built-in proxy, which say so in X-Forwarded-Proto. Cookies are marked Secure only then,
    /// since a browser drops a Secure cookie sent over plain HTTP (`http://<address>:8080`)
    /// and every page would ask to sign in again.
    static func isHTTPS(_ req: Request) -> Bool {
        if let proto = req.headers.first(name: "X-Forwarded-Proto")?.split(separator: ",").first {
            return proto.trimmingCharacters(in: .whitespaces).lowercased() == "https"
        }
        return req.application.http.server.configuration.tlsConfiguration != nil
    }

    /// The signed-in web user, or a redirect to the sign-in page, which comes back here
    /// with the same query (`/download/<id>?version=3`).
    static func requireUser(_ req: Request, scope: Scope = .read) throws -> AuthContext {
        guard let context = req.authContext else {
            let here = req.url.query.map { req.url.path + "?" + $0 } ?? req.url.path
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
            let next = here.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "/"
            throw Abort.redirect(to: "/login?next=\(next)")
        }
        guard context.allows(scope) else { throw AtticError.forbidden }
        return context
    }

    /// The header that names a download. File names are other people's text: line breaks,
    /// quotes and backslashes would let one add headers of its own.
    static func contentDisposition(_ name: String, inline: Bool = false) -> String {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "download"
        var ascii = ""
        for scalar in name.unicodeScalars where (0x20 ..< 0x7F).contains(scalar.value) && scalar != "\"" && scalar != "\\" {
            ascii.unicodeScalars.append(scalar)
        }
        return "\(inline ? "inline" : "attachment"); filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }

    /// Sends a file from disk, as a download or for viewing in the page.
    static func stream(_ path: String, name: String, inline: Bool, req: Request) async throws -> Response {
        let response = try await req.fileio.asyncStreamFile(at: path)
        response.headers.replaceOrAdd(name: .contentDisposition, value: self.contentDisposition(name, inline: inline))
        response.headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        if inline {
            // Shared files are someone else's content: never let them run as a page here.
            // A PDF can't be sandboxed (browsers then refuse to draw it), but it still gets no
            // scripts, plugins or outside requests, and only this site may frame it.
            let isPDF = FileType.of(name) == .pdf
            response.headers.replaceOrAdd(
                name: "Content-Security-Policy",
                value: isPDF
                    ? "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'self'"
                    : "sandbox; default-src 'none'; img-src 'self'; media-src 'self'; frame-ancestors 'self'",
            )
            response.headers.replaceOrAdd(name: "Cache-Control", value: "private, no-cache")
        }
        return response
    }

    /// Whether a request comes from the home network (or Tailscale), not the internet.
    static func isLocal(_ req: Request) -> Bool {
        self.isPrivateAddress(req.clientIP)
    }

    static func isPrivateAddress(_ ip: String) -> Bool {
        if ip == "::1" || ip.hasPrefix("127.") || ip.hasPrefix("10.") || ip.hasPrefix("192.168.") { return true }
        let lower = ip.lowercased()
        if lower.hasPrefix("fc") || lower.hasPrefix("fd") || lower.hasPrefix("fe80:") { return true }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 172, (16...31).contains(parts[1]) { return true }
        if parts[0] == 100, (64...127).contains(parts[1]) { return true } // Tailscale's range
        return false
    }
}

extension Abort {
    static func redirect(to location: String) -> Abort {
        Abort(.seeOther, headers: ["Location": location])
    }
}
