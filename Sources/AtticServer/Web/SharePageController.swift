import AtticAPI
import Crypto
import Fluent
import Vapor

/// The page a share link opens: `/files/<token>`. Anyone with the link can view; a
/// private link asks for its password first, and can require an Attic sign-in.
struct SharePageController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let files = routes.grouped("files", ":token")
        files.get(use: self.page)
        files.post(use: self.unlock)
        files.get("i", ":itemID", use: self.page)
        files.get("download", use: self.download)
        files.get("download", ":itemID", use: self.download)
        files.get("view", ":itemID", use: self.view)
        files.get("peaks", ":itemID", use: self.peaks)
    }

    /// A resolved link: the record, its top item and the server's settings.
    struct Resolved {
        var link: ShareLinkRecord
        var root: ItemRecord
        var settings: ServerSettings
    }

    /// A usable link, or the page to answer with instead.
    enum Resolution {
        case success(Resolved)
        case failure(Response)
    }

    struct Message: Encodable {
        var title: String
        var serverName: String
        var heading: String
        var message: String
        var actionHref: String?
        var actionTitle: String?
    }

    static func message(_ req: Request, status: HTTPStatus, heading: String, message: String) async throws -> Response {
        let settings = try await req.settings.current()
        return try await req.view.render("message", Message(
            title: "\(heading) – Attic",
            serverName: settings.name,
            heading: heading,
            message: message,
        )).encodeResponse(status: status, for: req)
    }

    /// Finds an active link, or answers with the page explaining why it doesn't work.
    func resolve(_ req: Request) async throws -> Resolution {
        let settings = try await req.settings.current()
        guard let token = req.parameters.get("token"),
              let link = try await ShareLinkRecord.query(on: req.db).filter(\.$token == token).first(),
              let root = try await ItemRecord.find(link.itemID, on: req.db), !root.isDeleted
        else {
            return try await .failure(Self.message(req, status: .notFound, heading: "Link not found",
                                                   message: "This link doesn't exist, or what it shared was deleted."))
        }
        guard settings.publicLinksEnabled else {
            return try await .failure(Self.message(req, status: .forbidden, heading: "Links are off",
                                                   message: "The person who runs this Attic has turned share links off."))
        }
        guard link.isActive() else {
            let expired = link.revokedAt == nil
            return try await .failure(Self.message(req, status: .gone, heading: expired ? "This link has expired" : "This link was turned off",
                                                   message: "Ask the person who sent it for a new one."))
        }
        if link.requireSignIn, req.authContext == nil {
            let response = req.redirect(to: "/login?next=\(req.url.path)")
            return .failure(response)
        }
        return .success(Resolved(link: link, root: root, settings: settings))
    }

    // MARK: Password

    static func cookieName(_ token: String) -> String { "attic_link_\(token.prefix(12))" }

    /// Proof the password was entered: an HMAC of the token under the server's key, so it
    /// can't be forged and stops working if the link's password changes.
    static func unlockProof(_ link: ShareLinkRecord, key: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data((link.token + (link.passwordHash ?? "")).utf8), using: SymmetricKey(data: key))
        return Data(mac).base64EncodedString()
    }

    static func isUnlocked(_ link: ShareLinkRecord, req: Request) -> Bool {
        guard link.passwordHash != nil else { return true }
        let proof = req.cookies[self.cookieName(link.token)]?.string
        return proof == self.unlockProof(link, key: req.application.identity.signingKeyData)
    }

    struct PasswordContext: Encodable {
        var title: String
        var serverName: String
        var error: String?
    }

    struct PasswordForm: Content {
        var password: String
    }

    func passwordPage(_ resolved: Resolved, error: String?, status: HTTPStatus = .ok, req: Request) async throws -> Response {
        try await req.view.render("share-password", PasswordContext(
            title: "\(resolved.root.name) – shared from Attic",
            serverName: resolved.settings.name,
            error: error,
        )).encodeResponse(status: status, for: req)
    }

    @Sendable
    func unlock(req: Request) async throws -> Response {
        let resolved: Resolved
        switch try await self.resolve(req) {
        case let .failure(response): return response
        case let .success(value): resolved = value
        }
        guard let hash = resolved.link.passwordHash else { return req.redirect(to: "/files/\(resolved.link.token)") }
        let limiter = req.application.linkPasswordLimiter
        let key = "link:\(resolved.link.token):\(req.clientIP)"
        do {
            try await limiter.check(key)
        } catch {
            return try await self.passwordPage(resolved, error: "Too many tries. Wait a few minutes and try again.", status: .tooManyRequests, req: req)
        }
        let form = try req.content.decode(PasswordForm.self)
        guard try await req.password.async.verify(form.password, created: hash) else {
            await limiter.recordFailure(key)
            return try await self.passwordPage(resolved, error: "That password isn't right.", status: .unauthorized, req: req)
        }
        await limiter.reset(key)
        let response = req.redirect(to: "/files/\(resolved.link.token)")
        response.cookies[Self.cookieName(resolved.link.token)] = HTTPCookies.Value(
            string: Self.unlockProof(resolved.link, key: req.application.identity.signingKeyData),
            maxAge: 12 * 3600,
            path: "/files/\(resolved.link.token)",
            isSecure: Web.isHTTPS(req),
            isHTTPOnly: true,
            sameSite: .lax,
        )
        return response
    }

    // MARK: Pages

    struct Row: Encodable {
        var name: String
        var href: String
        var icon: String
        var thumb: String?
        var meta: String
        var modified: String
        var size: String
        var downloadHref: String?
    }

    struct PageContext: Encodable {
        var title: String
        var name: String
        var serverName: String
        var crumbs: [Web.Crumb]
        var expires: String?
        var downloadHref: String?
        var isFolder: Bool
        var summary: String
        var items: [Row]
        var preview: FilePreview?
        var icon: String
        var sharedBy: String
        var sharerInitials: String
        var sharedAt: String
        var kind: String
        var size: String
        var modified: String
        var access: String
    }

    /// An item inside the link: the link's own item or something below it.
    func target(_ resolved: Resolved, req: Request) async throws -> ItemRecord? {
        guard let id = req.parameters.get("itemID", as: UUID.self) else { return resolved.root }
        guard let item = try await ItemRecord.find(id, on: req.db), !item.isDeleted else { return nil }
        if try id == resolved.root.requireID() { return item }
        return try await req.store.isDescendant(item, of: resolved.root, on: req.db) ? item : nil
    }

    @Sendable
    func page(req: Request) async throws -> Response {
        let resolved: Resolved
        switch try await self.resolve(req) {
        case let .failure(response): return response
        case let .success(value): resolved = value
        }
        guard Self.isUnlocked(resolved.link, req: req) else {
            return try await self.passwordPage(resolved, error: nil, req: req)
        }
        guard let item = try await self.target(resolved, req: req) else {
            return try await Self.message(req, status: .notFound, heading: "Not found", message: "That isn't part of this link.")
        }
        let link = resolved.link
        let token = link.token
        let rootID = try resolved.root.requireID()
        let itemID = try item.requireID()
        let zone = resolved.settings.timeZone
        let sharer = try await UserRecord.find(link.createdBy, on: req.db)

        // Breadcrumbs from the link's item down to this one.
        var crumbs: [Web.Crumb] = []
        var current = item.parentID
        while let id = current, itemID != rootID, let parent = try await ItemRecord.find(id, on: req.db) {
            let href = id == rootID ? "/files/\(token)" : "/files/\(token)/i/\(id.uuidString)"
            crumbs.insert(Web.Crumb(id: id, name: parent.name, href: href), at: 0)
            if id == rootID { break }
            current = parent.parentID
        }

        var context = PageContext(
            title: "\(item.name) – shared from Attic",
            name: item.name,
            serverName: resolved.settings.name,
            crumbs: crumbs,
            expires: link.expiresAt.map(Web.day),
            downloadHref: nil,
            isFolder: item.kind == .folder,
            summary: "",
            items: [],
            preview: nil,
            icon: Web.icon(item.kind, name: item.name),
            sharedBy: sharer?.displayName ?? "",
            sharerInitials: Web.initials(sharer?.displayName ?? ""),
            sharedAt: Web.day(link.createdAt ?? Date()),
            kind: Web.kindDescription(item.name),
            size: Web.size(item.size),
            modified: Web.date(item.modifiedAt, timeZone: zone),
            access: link.allowDownload ? "View and download" : "View only",
        )
        if item.kind == .folder {
            let (children, _) = try await req.store.children(of: itemID, after: nil, limit: 5000)
            let sorted = children.sorted { ($0.kind == .folder ? 0 : 1, $0.name.lowercased()) < ($1.kind == .folder ? 0 : 1, $1.name.lowercased()) }
            context.summary = "\(sorted.count) items · \(Web.size(sorted.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) }))"
            context.items = try sorted.map { child in
                let childID = try child.requireID()
                return Row(
                    name: child.name,
                    href: "/files/\(token)/i/\(childID.uuidString)",
                    icon: Web.icon(child.kind, name: child.name),
                    thumb: child.kind == .file && Web.hasThumbnail(child.name) ? "/files/\(token)/view/\(childID.uuidString)" : nil,
                    meta: Web.meta(child.kind, name: child.name, size: child.size),
                    modified: Web.date(child.modifiedAt, timeZone: zone),
                    size: child.kind == .folder ? "—" : Web.size(child.size),
                    downloadHref: link.allowDownload && child.kind == .file ? "/files/\(token)/download/\(childID.uuidString)" : nil,
                )
            }
        } else {
            if link.allowDownload {
                context.downloadHref = itemID == rootID ? "/files/\(token)/download" : "/files/\(token)/download/\(itemID.uuidString)"
            }
            var extra = [FilePreview.Detail(label: "Access", value: context.access)]
            if let expires = context.expires { extra.append(FilePreview.Detail(label: "Link expires", value: expires)) }
            context.preview = try await FilePreview.make(
                name: item.name,
                size: item.size,
                createdAt: item.createdAt,
                modifiedAt: item.modifiedAt,
                contentHash: item.contentHash,
                path: req.store.path(of: item),
                inlineHref: "/files/\(token)/view/\(itemID.uuidString)",
                downloadHref: context.downloadHref,
                timeZone: zone,
                extra: extra,
            )
        }
        let response: Response = try await req.view.render("share", context).encodeResponse(for: req)
        response.headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
        return response
    }

    private func file(_ req: Request, inline: Bool) async throws -> Response {
        let resolved: Resolved
        switch try await self.resolve(req) {
        case let .failure(response): return response
        case let .success(value): resolved = value
        }
        guard Self.isUnlocked(resolved.link, req: req) else { return req.redirect(to: "/files/\(resolved.link.token)") }
        guard inline || resolved.link.allowDownload else { throw Abort(.forbidden) }
        guard let item = try await self.target(resolved, req: req), item.kind == .file else { throw Abort(.notFound) }
        if !inline {
            resolved.link.downloadCount += 1
            try await resolved.link.update(on: req.db)
        }
        return try await Web.stream(req.store.path(of: item), name: item.name, inline: inline, req: req)
    }

    @Sendable
    func download(req: Request) async throws -> Response {
        try await self.file(req, inline: false)
    }

    @Sendable
    func view(req: Request) async throws -> Response {
        try await self.file(req, inline: true)
    }

    /// The audio player's waveform: open to anyone who can play the file.
    @Sendable
    func peaks(req: Request) async throws -> Response {
        let resolved: Resolved
        switch try await self.resolve(req) {
        case let .failure(response): return response
        case let .success(value): resolved = value
        }
        guard Self.isUnlocked(resolved.link, req: req) else { throw Abort(.unauthorized) }
        guard let item = try await self.target(resolved, req: req) else { throw Abort(.notFound) }
        return try await AudioPeaks.response(for: item, req: req)
    }
}
