import AtticAPI
import Fluent
import Vapor

/// The signed-in web session's cookies, and a file's bytes for the web app's pages (download,
/// view, thumbnail, waveform). The pages themselves are the React app's.
struct WebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        // The pages themselves are the React app's; these send a file's bytes.
        routes.get("download", ":itemID", use: self.download)
        routes.get("view", ":itemID", use: self.view)
        routes.get("thumb", ":itemID", use: self.thumb)
        routes.get("peaks", ":itemID", use: self.peaks)
    }

    // MARK: Session cookies (the sign-in screens themselves are in the React app)

    /// The web session is the device's refresh token, kept in an HttpOnly cookie.
    static func setSession(_ tokens: TokenResponse, remember: Bool, on response: Response, req: Request) {
        self.setSession(token: tokens.refreshToken, remember: remember, on: response, req: req)
    }

    /// Without Remember me the cookie has no expiry, so it goes when the browser quits. The
    /// cookie says which it is, so a visit can renew a remembered one and leave the other.
    static let sessionOnlyPrefix = "s."

    static func session(fromCookie value: String) -> (token: String, remember: Bool) {
        value.hasPrefix(self.sessionOnlyPrefix)
            ? (String(value.dropFirst(self.sessionOnlyPrefix.count)), false)
            : (value, true)
    }

    /// How long a web session lasts without being used. Each visit starts it over, so
    /// someone who uses Attic stays signed in until they sign out or the device is removed.
    static let sessionLifetime: TimeInterval = 180 * 86400

    static func setSession(token: String, remember: Bool, on response: Response, req: Request) {
        response.cookies[AuthenticateMiddleware.sessionCookie(for: req)] = HTTPCookies.Value(
            string: remember ? token : self.sessionOnlyPrefix + token,
            expires: remember ? Date().addingTimeInterval(self.sessionLifetime) : nil,
            maxAge: remember ? Int(self.sessionLifetime) : nil,
            path: "/",
            isSecure: Web.isHTTPS(req),
            isHTTPOnly: true,
            sameSite: .lax,
        )
    }

    /// Holds a sign-in waiting for its two-factor code, between the password (or Google or
    /// Apple) and the code screen.
    static let pendingCookie = "attic_code"
    static let securePendingCookie = "__Secure-attic_code"

    /// Kept apart by scheme like the session cookie, for the same reason.
    static func pendingCookie(for req: Request) -> String {
        Web.isHTTPS(req) ? self.securePendingCookie : self.pendingCookie
    }

    static func setPendingCookie(_ pending: String, on response: Response, req: Request) {
        response.cookies[Self.pendingCookie(for: req)] = HTTPCookies.Value(
            string: pending, maxAge: Int(SignInTickets.codeLifetime), path: "/",
            isSecure: Web.isHTTPS(req), isHTTPOnly: true, sameSite: .lax,
        )
    }

    /// Sends the browser to the code screen, a page of its own so password managers fill
    /// the one-time code there.
    static func askForCode(_ pending: String, req: Request) -> Response {
        let response = req.redirect(to: "/login/code")
        self.setPendingCookie(pending, on: response, req: req)
        return response
    }

    /// Answers that mustn't be kept: Back after signing in asks the server again.
    static func uncached(_ response: Response) -> Response {
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    /// Only same-site paths, so the sign-in page can't be used to bounce people elsewhere.
    static func safeNext(_ next: String?) -> String {
        guard let next, next.hasPrefix("/"), !next.hasPrefix("//"), !next.contains("\\"),
              // Browsers drop line breaks and tabs, so "/<tab>/elsewhere.com" would lead away.
              !next.unicodeScalars.contains(where: { $0.value < 0x20 })
        else { return "/browse" }
        return next
    }

    /// The link's token when `next` is a share page: `/files/<token>` or a page under it.
    static func shareToken(inPath path: String) -> String? {
        let parts = path.split(separator: "?").first?.split(separator: "/") ?? []
        guard parts.count >= 2, parts[0] == "files",
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return String(parts[1])
    }

    static func deviceName(_ req: Request) -> String {
        req.headers.first(name: .userAgent).map(Self.browserName) ?? "Web browser"
    }

    static func browserName(_ agent: String) -> String {
        let browser = agent.contains("Firefox") ? "Firefox" : agent.contains("Edg/") ? "Edge"
            : agent.contains("Chrome") ? "Chrome" : agent.contains("Safari") ? "Safari" : "Web browser"
        let system = agent.contains("iPhone") ? "iPhone" : agent.contains("iPad") ? "iPad" : agent.contains("Mac OS") ? "Mac"
            : agent.contains("Windows") ? "Windows" : agent.contains("Android") ? "Android" : agent.contains("Linux") ? "Linux" : nil
        return system.map { "\(browser) on \($0)" } ?? browser
    }

    // MARK: Files' bytes

    @Sendable
    func download(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        guard item.kind == .file else { throw Abort(.badRequest) }
        if let version = req.query[Int64.self, at: "version"], version != item.contentVersion {
            guard try await VersionRecord.query(on: req.db).filter(\.$itemID == id).filter(\.$contentVersion == version).first() != nil
            else { throw Abort(.notFound) }
            return try await Web.stream(req.store.versionPath(id, version), name: item.name, inline: false, req: req)
        }
        return try await Web.stream(req.store.path(of: item), name: item.name, inline: false, req: req)
    }

    /// A small picture of the file for list rows and grid tiles.
    @Sendable
    func thumb(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        return try await Thumbnails.response(for: item, req: req)
    }

    /// The file itself for the preview on its page: shown, never downloaded.
    @Sendable
    func view(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        guard item.kind == .file else { throw Abort(.badRequest) }
        return try await Web.stream(req.store.path(of: item), name: item.name, inline: true, req: req)
    }

    /// The waveform the audio player draws, so it needn't download the file to draw it.
    @Sendable
    func peaks(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        return try await AudioPeaks.response(for: item, req: req)
    }

    // MARK: List rows (still used by the server-rendered admin pages)

    struct ListAction: Encodable {
        var kind = "item"
        var name: String
        var title: String
        var id: UUID
        var label: String
        var style = ""
        var admin = false
        var extra: String?
    }

    struct ListRow: Encodable {
        var cells: [String]
        var actions: [ListAction]
        var href: String?
        /// A bar under one cell, such as quota use on the People list.
        var meter: Meter?
    }

    struct Meter: Encodable {
        var column: Int
        var percent: Int
        /// normal, warning, critical or full: the quota warning levels.
        var level: String

        static func quota(used: Int64, of quota: Int64?, column: Int) -> Meter? {
            guard let quota, quota > 0 else { return nil }
            let fraction = Double(used) / Double(quota)
            return Meter(column: column, percent: min(100, Int((fraction * 100).rounded())), level: QuotaLevel(fraction: fraction).rawValue)
        }
    }

    static func linkSummary(_ link: ShareLinkDTO) -> String {
        var parts: [String] = []
        if link.isFileRequest == true {
            parts.append("File request")
            parts.append(Self.count(link.uploadCount ?? 0, "file", "files") + " received")
        } else {
            parts.append(link.kind == .private ? "Private" : "Public")
        }
        if let expires = link.expiresAt { parts.append("expires \(Web.day(expires))") }
        if link.hasPassword { parts.append("password") }
        if let views = link.viewCount {
            var opened = "opened " + Self.count(views, "time", "times")
            if let last = link.lastViewedAt {
                opened += ", last \(Web.relative(last))"
                if let country = link.lastViewedCountry, let name = Locale(identifier: "en_US").localizedString(forRegionCode: country) {
                    opened += " from \(name)"
                }
            }
            parts.append(opened)
        }
        if link.isFileRequest != true {
            if !link.allowDownload {
                parts.append("view only")
            } else if let max = link.maxDownloads {
                parts.append("\(link.downloadCount) of \(max) downloads")
            } else {
                parts.append(Self.count(link.downloadCount, "download", "downloads"))
            }
        }
        if link.isHomeOnly { parts.append("works at home only") }
        return parts.joined(separator: " · ")
    }

    static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }
}
