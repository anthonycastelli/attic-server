import AtticAPI
import Fluent
import Vapor

/// What a share link's page shows (`/files/<token>` and `/files/<token>/i/<item>` in the web
/// app), unlocking a link with a password, and the link-preview tags those pages carry.
///
/// Anyone can call these: they check the link, its password, its expiry and whether it needs
/// a sign-in just as the link's byte routes (`SharePageController`) do.
struct ShareLinkAPI {
    func boot(_ web: any RoutesBuilder) {
        let links = web.grouped("links", ":token")
        links.get(use: self.page)
        links.get("items", ":itemID", use: self.page)
        links.post("unlock", use: self.unlock)
    }

    // MARK: The page

    struct Crumb: Encodable {
        var name: String
        var href: String
    }

    struct Row: Encodable {
        var name: String
        var href: String
        var icon: String
        var thumb: String?
        /// A bigger picture, for the gallery.
        var cover: String?
        var isVideo: Bool
        var meta: String
        var modified: String
        var size: String
        var downloadHref: String?
    }

    /// A file request: the page asks for files and shows nothing of the folder.
    struct FileRequest: Encodable {
        var askedBy: String
        var folderName: String
        var expires: String?
    }

    struct Page: Encodable {
        /// folder, file or request.
        var kind: String
        var token: String
        var name: String
        /// From the link's own item down to this one's folder.
        var crumbs: [Crumb] = []
        var expires: String?
        var sharedBy = ""
        var sharerInitials = ""
        var sharedAt = ""
        /// "View and download" or "View only".
        var access = ""
        var canDownload = false
        /// The link was downloaded as many times as its owner allowed.
        var downloadsUsedUp = false
        /// A folder: "12 items · 4 MB", what's in it, and whether it's shown as tiles.
        var summary: String?
        var items: [Row]?
        var isGallery = false
        /// Everything in the folder as one zip.
        var zipHref: String?
        /// A file: what the browser can show of it, and its details.
        var preview: FilePreview?
        var request: FileRequest?
    }

    @Sendable
    func page(req: Request) async throws -> Response {
        try await WebAPI.answering(req) {
            let resolved = try await self.usable(req)
            let link = resolved.link
            let token = link.token
            let itemParameter = req.parameters.get("itemID")
            if itemParameter == nil { await SharePageController.countView(link, req: req) }

            if link.allowUpload {
                let owner = try await UserRecord.find(link.createdBy, on: req.db)
                var page = Page(kind: "request", token: token, name: try await req.store.displayName(of: resolved.root))
                page.expires = link.expiresAt.map(Web.day)
                page.request = FileRequest(
                    askedBy: owner?.displayName ?? "Someone",
                    folderName: page.name,
                    expires: page.expires,
                )
                return try WebAPI.json(page, noReferrer: true)
            }

            guard let item = try await SharePageController.target(resolved, itemID: itemParameter, req: req) else {
                throw WebAPI.Problem(SharePageController.Problem.notInLink)
            }
            let canDownload = link.allowDownload && !link.downloadsUsedUp
            let rootID = try resolved.root.requireID()
            let itemID = try item.requireID()
            let zone = resolved.settings.timeZone
            let sharer = try await UserRecord.find(link.createdBy, on: req.db)

            var crumbs: [Crumb] = []
            var current = item.parentID
            while let id = current, itemID != rootID, let parent = try await ItemRecord.find(id, on: req.db) {
                let href = id == rootID ? "/files/\(token)" : "/files/\(token)/i/\(id.uuidString)"
                crumbs.insert(Crumb(name: parent.name, href: href), at: 0)
                if id == rootID { break }
                current = parent.parentID
            }

            var page = Page(kind: item.kind == .folder ? "folder" : "file", token: token, name: item.name)
            page.crumbs = crumbs
            page.expires = link.expiresAt.map(Web.day)
            page.sharedBy = sharer?.displayName ?? ""
            page.sharerInitials = Web.initials(sharer?.displayName ?? "")
            page.sharedAt = Web.day(link.createdAt ?? Date())
            page.access = canDownload ? "View and download" : "View only"
            page.canDownload = canDownload
            page.downloadsUsedUp = link.allowDownload && link.downloadsUsedUp

            if item.kind == .folder {
                let (children, _) = try await req.store.children(of: itemID, after: nil, limit: 5000)
                let sorted = children.sorted {
                    ($0.kind == .folder ? 0 : 1, $0.name.lowercased()) < ($1.kind == .folder ? 0 : 1, $1.name.lowercased())
                }
                page.summary = "\(sorted.count) items · \(Web.size(sorted.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) }))"
                let visible = sorted.filter { !$0.name.hasPrefix(".") }
                let media = visible.filter { $0.kind == .file && [.image, .video].contains(FileType.of($0.name)) }.count
                page.isGallery = media >= 3 && Double(media) >= Double(visible.count) * 0.6
                if canDownload, !visible.isEmpty {
                    page.zipHref = itemID == rootID ? "/files/\(token)/zip" : "/files/\(token)/zip/\(itemID.uuidString)"
                }
                page.items = try visible.map { child in
                    let childID = try child.requireID()
                    return Row(
                        name: child.name,
                        href: "/files/\(token)/i/\(childID.uuidString)",
                        icon: Web.icon(child.kind, name: child.name),
                        thumb: SharePageController.thumb(child, token: token, size: .small),
                        cover: SharePageController.thumb(child, token: token, size: .large),
                        isVideo: FileType.of(child.name) == .video,
                        meta: Web.meta(child.kind, name: child.name, size: child.size),
                        modified: Web.date(child.modifiedAt, timeZone: zone),
                        size: child.kind == .folder ? "—" : Web.size(child.size),
                        downloadHref: canDownload && child.kind == .file ? "/files/\(token)/download/\(childID.uuidString)" : nil,
                    )
                }
            } else {
                let downloadHref = canDownload
                    ? (itemID == rootID ? "/files/\(token)/download" : "/files/\(token)/download/\(itemID.uuidString)")
                    : nil
                var extra = [FilePreview.Detail(label: "Access", value: page.access)]
                if let expires = page.expires { extra.append(FilePreview.Detail(label: "Expires", value: expires)) }
                page.preview = try await FilePreview.make(
                    name: item.name,
                    size: item.size,
                    createdAt: item.createdAt,
                    modifiedAt: item.modifiedAt,
                    path: req.store.path(of: item),
                    inlineHref: "/files/\(token)/view/\(itemID.uuidString)",
                    downloadHref: downloadHref,
                    timeZone: zone,
                    extra: extra,
                )
            }
            return try WebAPI.json(page, noReferrer: true)
        }
    }

    /// The link, active, allowed for this request and unlocked; or the problem.
    func usable(_ req: Request) async throws -> SharePageController.Resolved {
        switch try await SharePageController.resolve(req, token: req.parameters.get("token")) {
        case let .failure(problem):
            throw WebAPI.Problem(problem)
        case let .success(resolved):
            guard SharePageController.isUnlocked(resolved.link, req: req) else {
                throw WebAPI.Problem(SharePageController.Problem.needsPassword)
            }
            return resolved
        }
    }

    // MARK: Password

    struct UnlockBody: Content {
        var password: String
    }

    /// Checks a private link's password and keeps the proof in an HttpOnly cookie for 12 hours,
    /// which the page and the link's downloads both see.
    @Sendable
    func unlock(req: Request) async throws -> Response {
        try await WebAPI.answering(req) {
            try WebAPI.requireWebHeader(req)
            let resolved: SharePageController.Resolved
            switch try await SharePageController.resolve(req, token: req.parameters.get("token")) {
            case let .failure(problem): throw WebAPI.Problem(problem)
            case let .success(value): resolved = value
            }
            guard let hash = resolved.link.passwordHash else { return Response(status: .noContent) }
            let limiter = req.application.linkPasswordLimiter
            let key = "link:\(resolved.link.token):\(req.clientIP)"
            do {
                try await limiter.check(key)
            } catch {
                throw WebAPI.Problem(.tooManyRequests, "Too many tries. Wait a few minutes and try again.", code: "tooManyTries")
            }
            let body = try req.content.decode(UnlockBody.self)
            guard try await req.password.async.verify(body.password, created: hash) else {
                await limiter.recordFailure(key)
                throw WebAPI.Problem(.unauthorized, "That password isn't right.", code: "wrongPassword")
            }
            await limiter.reset(key)
            let response = Response(status: .noContent)
            response.cookies[SharePageController.cookieName(resolved.link.token)] = HTTPCookies.Value(
                string: SharePageController.unlockProof(resolved.link, key: req.application.identity.signingKeyData),
                maxAge: 12 * 3600,
                // The page's data comes from /api and its downloads from /files: both need it.
                path: "/",
                isSecure: Web.isHTTPS(req),
                isHTTPOnly: true,
                sameSite: .lax,
            )
            return response
        }
    }

    // MARK: Link-preview tags

    /// iMessage, Slack and the rest read a link's preview from the page's head without running
    /// scripts, so `/files/<token>` and `/files/<token>/i/<item>` get their Open Graph tags
    /// here. A link that can't be opened gets none; one with a password, a sign-in or that
    /// collects files gets the generic private-link card. Every share page also keeps its
    /// address out of the Referer it sends.
    static let head: SPA.HeadProvider = { req in
        let parts = req.url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.first == "files", parts.count == 2 || (parts.count == 4 && parts[2] == "i") else { return nil }
        let token = parts[1]
        let noReferrer = #"<meta name="referrer" content="no-referrer">"#
        let resolved: SharePageController.Resolved
        switch try await SharePageController.resolve(req, token: token) {
        case .failure(.needsSignIn):
            let settings = try await req.settings.current()
            return noReferrer + "\n  " + LinkPreview.privateTags(token: token, base: LinkPreview.baseURL(settings, req: req), needsSignIn: true).html
        case .failure:
            return noReferrer
        case let .success(value):
            resolved = value
        }
        let link = resolved.link
        let base = LinkPreview.baseURL(resolved.settings, req: req)
        if link.allowUpload || link.passwordHash != nil || link.requireSignIn {
            return noReferrer + "\n  " + LinkPreview.privateTags(token: token, base: base, needsSignIn: link.requireSignIn).html
        }
        guard let item = try await SharePageController.target(resolved, itemID: parts.count == 4 ? parts[3] : nil, req: req) else {
            return noReferrer
        }
        let itemID = try item.requireID()
        let rootID = try resolved.root.requireID()
        var childCount: Int?
        if item.kind == .folder {
            childCount = try await req.store.children(of: itemID, after: nil, limit: 5000).0.count
        }
        let og = try await SharePageController.tags(link, item: item, itemID: itemID == rootID ? nil : itemID, childCount: childCount,
                                                    base: base, settings: resolved.settings, req: req)
        return noReferrer + "\n  " + og.html
    }
}

/// Helpers for the web app's endpoints in this area.
enum WebAPI {
    /// A failure the web app tells apart by `code` (`APIError.code` in api.ts), with the
    /// reason to show.
    struct Problem: Error {
        var status: HTTPStatus
        var reason: String
        var code: String
        /// For a form: the field to point at.
        var field: String?

        init(_ status: HTTPStatus, _ reason: String, code: String, field: String? = nil) {
            self.status = status
            self.reason = reason
            self.code = code
            self.field = field
        }

        init(_ problem: SharePageController.Problem) {
            self.init(problem.status, problem.message, code: problem.rawValue)
        }

        struct Body: Encodable {
            var error: APIErrorCode
            var reason: String
            var code: String
            var field: String?
        }

        func response() throws -> Response {
            let body = Body(error: APIErrorMiddleware.code(for: self.status), reason: self.reason, code: self.code, field: self.field)
            return try WebAPI.json(body, status: self.status)
        }
    }

    /// Runs a handler, answering a `Problem` it throws as JSON.
    static func answering(_ req: Request, _ body: () async throws -> Response) async throws -> Response {
        do {
            return try await body()
        } catch let problem as Problem {
            return try problem.response()
        }
    }

    static func json(_ value: some Encodable, status: HTTPStatus = .ok, noReferrer: Bool = false) throws -> Response {
        var headers = HTTPHeaders()
        headers.contentType = .json
        headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        if noReferrer { headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer") }
        return Response(status: status, headers: headers, body: .init(data: try JSONEncoder().encode(value)))
    }

    /// Changes anyone can make without a session (unlocking a link, joining) still come only
    /// from Attic's own pages: another site's form can't send this header.
    static func requireWebHeader(_ req: Request) throws {
        guard req.headers.first(name: "X-Attic-Web") == "1" else {
            throw Problem(.forbidden, "This request has to come from Attic's own pages.", code: "notFromAttic")
        }
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" {
            throw Problem(.forbidden, "This request has to come from Attic's own pages.", code: "notFromAttic")
        }
    }
}
