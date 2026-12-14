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
        files.get("preview.jpg", use: self.previewImage)
        files.get("i", ":itemID", "preview.jpg", use: self.previewImage)
        files.get("download", use: self.download)
        files.get("download", ":itemID", use: self.download)
        files.get("view", ":itemID", use: self.view)
        files.get("peaks", ":itemID", use: self.peaks)
        files.get("thumb", ":itemID", use: self.thumb)
        files.get("zip", use: self.zip)
        files.get("zip", ":itemID", use: self.zip)
        files.post("uploads", use: self.startRequestUpload)
        files.put("uploads", ":uploadID", ":index", use: self.putRequestChunk)
        files.post("uploads", ":uploadID", "commit", use: self.commitRequestUpload)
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
        var og: LinkPreview.OpenGraph?
    }

    struct PasswordForm: Content {
        var password: String
    }

    func passwordPage(_ resolved: Resolved, error: String?, status: HTTPStatus = .ok, req: Request) async throws -> Response {
        // The page says nothing about what the link shares until the password is in.
        try await req.view.render("share-password", PasswordContext(
            title: "A private link – shared from Attic",
            serverName: resolved.settings.name,
            error: error,
            og: LinkPreview.privateTags(token: resolved.link.token, base: LinkPreview.baseURL(resolved.settings, req: req), needsSignIn: false),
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
        /// A bigger picture, for the gallery.
        var cover: String?
        var isVideo: Bool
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
        var og: LinkPreview.OpenGraph?
        /// Everything in the folder as one zip.
        var zipHref: String?
        /// Mostly photos and videos: shown as tiles rather than a list.
        var isGallery = false
    }

    /// An item inside the link: the link's own item or something below it.
    func target(_ resolved: Resolved, req: Request) async throws -> ItemRecord? {
        // A file request shows none of what's in its folder.
        if resolved.link.allowUpload { return nil }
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
        if req.parameters.get("itemID") == nil { await Self.countView(resolved.link, req: req) }
        if resolved.link.allowUpload { return try await self.requestPage(resolved, req: req) }
        guard let item = try await self.target(resolved, req: req) else {
            return try await Self.message(req, status: .notFound, heading: "Not found", message: "That isn't part of this link.")
        }
        let link = resolved.link
        let token = link.token
        let canDownload = link.allowDownload && !link.downloadsUsedUp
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
            access: canDownload ? "View and download" : "View only",
        )
        let base = LinkPreview.baseURL(resolved.settings, req: req)
        if item.kind == .folder {
            let (children, _) = try await req.store.children(of: itemID, after: nil, limit: 5000)
            let sorted = children.sorted { ($0.kind == .folder ? 0 : 1, $0.name.lowercased()) < ($1.kind == .folder ? 0 : 1, $1.name.lowercased()) }
            context.og = try await self.tags(link, item: item, itemID: itemID == rootID ? nil : itemID, childCount: sorted.count,
                                             base: base, settings: resolved.settings, req: req)
            context.summary = "\(sorted.count) items · \(Web.size(sorted.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) }))"
            let visible = sorted.filter { !$0.name.hasPrefix(".") }
            let media = visible.filter { $0.kind == .file && [.image, .video].contains(FileType.of($0.name)) }.count
            context.isGallery = media >= 3 && Double(media) >= Double(visible.count) * 0.6
            if canDownload, !visible.isEmpty {
                context.zipHref = itemID == rootID ? "/files/\(token)/zip" : "/files/\(token)/zip/\(itemID.uuidString)"
            }
            context.items = try visible.map { child in
                let childID = try child.requireID()
                return Row(
                    name: child.name,
                    href: "/files/\(token)/i/\(childID.uuidString)",
                    icon: Web.icon(child.kind, name: child.name),
                    thumb: Self.thumb(child, token: token, size: .small),
                    cover: Self.thumb(child, token: token, size: .large),
                    isVideo: FileType.of(child.name) == .video,
                    meta: Web.meta(child.kind, name: child.name, size: child.size),
                    modified: Web.date(child.modifiedAt, timeZone: zone),
                    size: child.kind == .folder ? "—" : Web.size(child.size),
                    downloadHref: canDownload && child.kind == .file ? "/files/\(token)/download/\(childID.uuidString)" : nil,
                )
            }
        } else {
            context.og = try await self.tags(link, item: item, itemID: itemID == rootID ? nil : itemID, childCount: nil,
                                             base: base, settings: resolved.settings, req: req)
            if canDownload {
                context.downloadHref = itemID == rootID ? "/files/\(token)/download" : "/files/\(token)/download/\(itemID.uuidString)"
            }
            var extra = [FilePreview.Detail(label: "Access", value: context.access)]
            if let expires = context.expires { extra.append(FilePreview.Detail(label: "Expires", value: expires)) }
            context.preview = try await FilePreview.make(
                name: item.name,
                size: item.size,
                createdAt: item.createdAt,
                modifiedAt: item.modifiedAt,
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

    /// A link anyone can open shows what it shares; one with a password or a sign-in doesn't.
    /// The picture is drawn now (briefly waited for) so the tags can give its real size.
    func tags(
        _ link: ShareLinkRecord, item: ItemRecord, itemID: UUID?, childCount: Int?, base: String,
        settings: ServerSettings, req: Request,
    ) async throws -> LinkPreview.OpenGraph {
        if link.passwordHash != nil || link.requireSignIn {
            return LinkPreview.privateTags(token: link.token, base: base, needsSignIn: link.requireSignIn)
        }
        var og = LinkPreview.tags(
            name: item.name,
            description: LinkPreview.description(kind: item.kind, name: item.name, size: item.size, childCount: childCount),
            token: link.token,
            itemID: itemID,
            base: base,
        )
        let subject = try await Self.subject(item, childCount: childCount, settings: settings, req: req)
        if let path = await req.application.previewImages.image(for: subject, within: .seconds(3)),
           let size = PreviewImages.size(ofJPEG: path) {
            og.imageWidth = size.width
            og.imageHeight = size.height
        } else if item.kind == .file, [.image, .video].contains(FileType.of(item.name)) {
            og.imageWidth = nil
            og.imageHeight = nil
        }
        return og
    }

    static func subject(_ item: ItemRecord, childCount: Int?, settings: ServerSettings, req: Request) async throws -> PreviewImages.Subject {
        try await PreviewImages.Subject(
            itemID: item.requireID(),
            name: item.name,
            kind: item.kind,
            size: item.size,
            modifiedAt: item.modifiedAt,
            contentHash: item.contentHash,
            path: item.kind == .file ? req.store.path(of: item) : nil,
            childCount: childCount,
            serverName: settings.name,
        )
    }

    // MARK: Preview picture

    /// The picture apps show for the link. An expired, turned-off or unknown link has none;
    /// a link with a password or a sign-in gets the same card as every other such link;
    /// a view-only link still has one.
    @Sendable
    func previewImage(req: Request) async throws -> Response {
        let settings = try await req.settings.current()
        guard settings.publicLinksEnabled,
              let token = req.parameters.get("token"),
              let link = try await ShareLinkRecord.query(on: req.db).filter(\.$token == token).first(),
              let root = try await ItemRecord.find(link.itemID, on: req.db), !root.isDeleted
        else { throw Abort(.notFound) }
        guard link.isActive() else { throw Abort(.gone) }

        let images = req.application.previewImages
        let path: String
        if link.passwordHash != nil || link.requireSignIn || link.allowUpload {
            path = await images.privateCard()
        } else {
            let resolved = Resolved(link: link, root: root, settings: settings)
            guard let item = try await self.target(resolved, req: req) else { throw Abort(.notFound) }
            var childCount: Int?
            if item.kind == .folder {
                childCount = try await req.store.children(of: item.requireID(), after: nil, limit: 5000).0.count
            }
            path = try await images.image(for: Self.subject(item, childCount: childCount, settings: settings, req: req))
        }
        let response = try await req.fileio.asyncStreamFile(at: path, mediaType: .jpeg)
        response.headers.replaceOrAdd(name: .cacheControl, value: "public, max-age=3600")
        response.headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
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
        if !inline, resolved.link.downloadsUsedUp {
            return try await Self.message(req, status: .gone, heading: "No downloads left",
                                          message: "This link has been downloaded as many times as its owner allowed.")
        }
        guard let item = try await self.target(resolved, req: req), item.kind == .file else { throw Abort(.notFound) }
        if !inline {
            resolved.link.downloadCount += 1
            try await resolved.link.update(on: req.db)
        }
        return try await Web.stream(req.store.path(of: item), name: item.name, inline: inline, req: req)
    }

    /// A file's picture inside a link: drawn when the server can, else the image itself.
    static func thumb(_ item: ItemRecord, token: String, size: ThumbnailSize) -> String? {
        guard item.kind == .file, let id = item.id?.uuidString else { return nil }
        if Thumbnails.canDraw(item.name), Thumbnails.toolsInstalled {
            return "/files/\(token)/thumb/\(id)?size=\(size.rawValue)&v=\(item.contentVersion)"
        }
        return Web.hasThumbnail(item.name) ? "/files/\(token)/view/\(id)" : nil
    }

    @Sendable
    func thumb(req: Request) async throws -> Response {
        let resolved: Resolved
        switch try await self.resolve(req) {
        case let .failure(response): return response
        case let .success(value): resolved = value
        }
        guard Self.isUnlocked(resolved.link, req: req), let item = try await self.target(resolved, req: req) else {
            throw Abort(.notFound)
        }
        return try await Thumbnails.response(for: item, req: req)
    }

    /// A folder in the link, everything in it, as one zip. It counts as one download.
    @Sendable
    func zip(req: Request) async throws -> Response {
        let resolved: Resolved
        switch try await self.resolve(req) {
        case let .failure(response): return response
        case let .success(value): resolved = value
        }
        guard Self.isUnlocked(resolved.link, req: req) else { return req.redirect(to: "/files/\(resolved.link.token)") }
        guard resolved.link.allowDownload else { throw Abort(.forbidden) }
        if resolved.link.downloadsUsedUp {
            return try await Self.message(req, status: .gone, heading: "No downloads left",
                                          message: "This link has been downloaded as many times as its owner allowed.")
        }
        guard let folder = try await self.target(resolved, req: req), folder.kind == .folder else { throw Abort(.notFound) }
        let name = folder.name
        let zip = try await ZipStream(entries: req.store.zipEntries(of: folder, named: name))
        resolved.link.downloadCount += 1
        try await resolved.link.update(on: req.db)

        let fileio = req.fileio
        let logger = req.logger
        let response = Response(status: .ok, body: .init(managedAsyncStream: { writer in
            try await zip.write(to: writer, fileio: fileio, logger: logger)
        }, count: Int(zip.length)))
        let encoded = (name + ".zip").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "attic.zip"
        let ascii = name.replacingOccurrences(of: "\"", with: "").unicodeScalars.filter(\.isASCII).map(String.init).joined()
        response.headers.contentType = HTTPMediaType(type: "application", subType: "zip")
        response.headers.replaceOrAdd(name: .contentDisposition,
                                      value: "attachment; filename=\"\(ascii).zip\"; filename*=UTF-8''\(encoded)")
        response.headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        return response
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
