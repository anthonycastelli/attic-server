import AtticAPI
import Crypto
import Fluent
import SQLKit
import Vapor

/// A share link's bytes: `/files/<token>/download`, `view`, `thumb`, `peaks`, `zip` and the
/// link-preview picture, plus a file request's uploads. The page itself (`/files/<token>`
/// and `/files/<token>/i/<item>`) is the web app's, fed by `ShareLinkAPI`. Anyone with the
/// link can use these; a private link needs its password first, and can require a sign-in.
struct SharePageController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let files = routes.grouped("files", ":token")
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

    /// Why a link can't be used right now. The web app shows `heading` and `message`; the
    /// byte routes answer with `status`.
    enum Problem: String, Error {
        case notFound, linksOff, expired, revoked, needsSignIn, needsPassword, notInLink, noDownloadsLeft

        var status: HTTPStatus {
            switch self {
            case .notFound, .notInLink: .notFound
            case .linksOff: .forbidden
            case .expired, .revoked, .noDownloadsLeft: .gone
            case .needsSignIn, .needsPassword: .unauthorized
            }
        }

        var heading: String {
            switch self {
            case .notFound: "Link not found"
            case .linksOff: "Links are off"
            case .expired: "This link has expired"
            case .revoked: "This link was turned off"
            case .needsSignIn: "Sign in to open this link"
            case .needsPassword: "A private link – shared from Attic"
            case .notInLink: "Not found"
            case .noDownloadsLeft: "No downloads left"
            }
        }

        var message: String {
            switch self {
            case .notFound: "This link doesn't exist, or what it shared was deleted."
            case .linksOff: "The person who runs this Attic has turned share links off."
            case .expired, .revoked: "Ask the person who sent it for a new one."
            case .needsSignIn: "This link is only for people with an account on this Attic."
            case .needsPassword: "This link needs a password. Ask the person who sent it."
            case .notInLink: "That isn't part of this link."
            case .noDownloadsLeft: "This link has been downloaded as many times as its owner allowed."
            }
        }
    }

    /// Finds an active link the request may use, or says why not. Doesn't check the password.
    static func resolve(_ req: Request, token: String?) async throws -> Result<Resolved, Problem> {
        let settings = try await req.settings.current()
        guard let token,
              let link = try await ShareLinkRecord.query(on: req.db).filter(\.$token == token).first(),
              let root = try await ItemRecord.find(link.itemID, on: req.db), !root.isDeleted
        else { return .failure(.notFound) }
        guard settings.publicLinksEnabled else { return .failure(.linksOff) }
        guard link.isActive() else { return .failure(link.revokedAt == nil ? .expired : .revoked) }
        if link.requireSignIn, req.authContext == nil { return .failure(.needsSignIn) }
        return .success(Resolved(link: link, root: root, settings: settings))
    }

    /// The link behind a byte route, unlocked: a sign-in link sends people to sign in, a
    /// locked one back to its page for the password, and anything else that's wrong is an error.
    func unlocked(_ req: Request) async throws -> Resolved {
        let token = req.parameters.get("token")
        switch try await Self.resolve(req, token: token) {
        case let .failure(problem):
            if problem == .needsSignIn {
                throw Abort.redirect(to: "/login?next=" + (("/files/" + (token ?? "")).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "%2F"))
            }
            throw Abort(problem.status, reason: problem.message)
        case let .success(resolved):
            guard Self.isUnlocked(resolved.link, req: req) else { throw Abort.redirect(to: "/files/\(resolved.link.token)") }
            return resolved
        }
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

    /// An item inside the link: the link's own item or something below it.
    static func target(_ resolved: Resolved, itemID: String?, req: Request) async throws -> ItemRecord? {
        // A file request shows none of what's in its folder.
        if resolved.link.allowUpload { return nil }
        guard let itemID else { return resolved.root }
        guard let id = UUID(uuidString: itemID) else { return nil }
        guard let item = try await ItemRecord.find(id, on: req.db), !item.isDeleted else { return nil }
        if try id == resolved.root.requireID() { return item }
        return try await req.store.isDescendant(item, of: resolved.root, on: req.db) ? item : nil
    }

    /// A link anyone can open shows what it shares; one with a password or a sign-in doesn't.
    /// The picture is drawn now (briefly waited for) so the tags can give its real size.
    static func tags(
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
            guard let item = try await Self.target(resolved, itemID: req.parameters.get("itemID"), req: req) else { throw Abort(.notFound) }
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
        let resolved = try await self.unlocked(req)
        guard inline || resolved.link.allowDownload else { throw Abort(.forbidden) }
        if !inline, resolved.link.downloadsUsedUp { throw Self.noDownloadsLeft }
        guard let item = try await Self.target(resolved, itemID: req.parameters.get("itemID"), req: req), item.kind == .file else { throw Abort(.notFound) }
        let response = try await Web.stream(req.store.path(of: item), name: item.name, inline: inline, req: req)
        if !inline, response.status != .notModified { try await self.countDownload(resolved.link, req: req) }
        return response
    }

    private static var noDownloadsLeft: Abort { Abort(Problem.noDownloadsLeft.status, reason: Problem.noDownloadsLeft.message) }

    /// Counts one download, or refuses it when the link has none left. The database checks
    /// the limit and counts in one step, so downloads started together can't all slip past.
    /// Asking about the file (HEAD) isn't a download, and neither is carrying on with one,
    /// except on a link with a limit: there every part asked for counts, or asking for all
    /// but the first byte would be free.
    private func countDownload(_ link: ShareLinkRecord, req: Request) async throws {
        if req.method == .HEAD { return }
        if link.maxDownloads == nil, let range = req.headers.first(name: .range), !range.hasPrefix("bytes=0-") { return }
        guard let sql = req.db as? any SQLDatabase else { throw AtticError(.internalError, "Links need SQLite.") }
        let id = try link.requireID()
        let counted = try await req.store.exclusive {
            try await sql.raw("""
            UPDATE share_links SET download_count = download_count + 1
            WHERE id = \(bind: id) AND (max_downloads IS NULL OR download_count < max_downloads) RETURNING id
            """).all().count
        }
        guard counted > 0 else { throw Self.noDownloadsLeft }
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
        guard case let .success(resolved) = try await Self.resolve(req, token: req.parameters.get("token")),
              Self.isUnlocked(resolved.link, req: req), let item = try await Self.target(resolved, itemID: req.parameters.get("itemID"), req: req) else {
            throw Abort(.notFound)
        }
        return try await Thumbnails.response(for: item, req: req)
    }

    /// A folder in the link, everything in it, as one zip. It counts as one download.
    @Sendable
    func zip(req: Request) async throws -> Response {
        let resolved = try await self.unlocked(req)
        guard resolved.link.allowDownload else { throw Abort(.forbidden) }
        if resolved.link.downloadsUsedUp { throw Self.noDownloadsLeft }
        guard let folder = try await Self.target(resolved, itemID: req.parameters.get("itemID"), req: req), folder.kind == .folder else { throw Abort(.notFound) }
        let name = folder.name
        let zip = try await ZipStream(entries: req.store.zipEntries(of: folder, named: name))
        try await self.countDownload(resolved.link, req: req)

        let fileio = req.fileio
        let logger = req.logger
        let response = Response(status: .ok, body: .init(managedAsyncStream: { writer in
            try await zip.write(to: writer, fileio: fileio, logger: logger)
        }, count: Int(zip.length)))
        response.headers.contentType = HTTPMediaType(type: "application", subType: "zip")
        response.headers.replaceOrAdd(name: .contentDisposition, value: Web.contentDisposition(name + ".zip"))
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
        switch try await Self.resolve(req, token: req.parameters.get("token")) {
        case let .failure(problem): throw Abort(problem.status)
        case let .success(value): resolved = value
        }
        guard Self.isUnlocked(resolved.link, req: req) else { throw Abort(.unauthorized) }
        guard let item = try await Self.target(resolved, itemID: req.parameters.get("itemID"), req: req) else { throw Abort(.notFound) }
        return try await AudioPeaks.response(for: item, req: req)
    }
}
