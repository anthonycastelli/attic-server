import AtticAPI
import Fluent
import Vapor

/// A file request: a link to a folder that lets anyone with it add files, and see nothing.
/// Uploads use the same chunked sessions as the apps, made for the link's owner.
extension SharePageController {
    struct RequestContext: Encodable {
        var title: String
        var serverName: String
        var folderName: String
        var askedBy: String
        var expires: String?
        var token: String
        var og: LinkPreview.OpenGraph?
    }

    func requestPage(_ resolved: Resolved, req: Request) async throws -> Response {
        let owner = try await UserRecord.find(resolved.link.createdBy, on: req.db)
        let folderName = try await req.store.displayName(of: resolved.root)
        let base = LinkPreview.baseURL(resolved.settings, req: req)
        let context = RequestContext(
            title: "Send files to \(owner?.displayName ?? "Attic")",
            serverName: resolved.settings.name,
            folderName: folderName,
            askedBy: owner?.displayName ?? "Someone",
            expires: resolved.link.expiresAt.map(Web.day),
            token: resolved.link.token,
            og: LinkPreview.privateTags(token: resolved.link.token, base: base, needsSignIn: resolved.link.requireSignIn),
        )
        let response: Response = try await req.view.render("file-request", context).encodeResponse(for: req)
        response.headers.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
        return response
    }

    /// Counts an opening of the link's page, leaving out apps fetching a link preview.
    static func countView(_ link: ShareLinkRecord, req: Request) async {
        let agent = req.headers.first(name: .userAgent)?.lowercased() ?? ""
        let previewers = ["bot", "facebookexternalhit", "whatsapp", "telegram", "slack", "discord", "preview", "curl"]
        guard !previewers.contains(where: agent.contains) else { return }
        link.viewCount += 1
        link.lastViewedAt = Date()
        // Cloudflare says which country a visitor is in when the server is reached through it.
        if let country = req.headers.first(name: "CF-IPCountry")?.uppercased(), country.count == 2, country != "XX" {
            link.lastViewedCountry = country
        }
        try? await link.update(on: req.db)
    }

    struct StartRequestUpload: Content {
        var name: String
        var size: Int64
        var sha256: String
    }

    struct CommitRequestUpload: Content {
        var sender: String?
    }

    /// The link, checked as one that takes files right now.
    private func requestLink(_ req: Request) async throws -> Resolved {
        guard case let .success(resolved) = try await self.resolve(req), resolved.link.allowUpload,
              Self.isUnlocked(resolved.link, req: req)
        else { throw Abort(.notFound) }
        return resolved
    }

    private func owner(_ link: ShareLinkRecord) -> Actor {
        Actor(userID: link.createdBy, deviceName: "File request")
    }

    @Sendable
    func startRequestUpload(req: Request) async throws -> UploadSessionDTO {
        let resolved = try await self.requestLink(req)
        let body = try req.content.decode(StartRequestUpload.self)
        let parentID = try resolved.root.requireID()
        let name = try await Self.unusedName(Self.safeName(body.name), in: parentID, req: req)
        let session = try await req.store.createUpload(
            CreateUploadRequest(parentID: parentID, name: name, size: body.size, sha256: body.sha256),
            by: self.owner(resolved.link),
        )
        return try SyncController.dto(session)
    }

    private func requestSession(_ req: Request, _ resolved: Resolved) async throws -> UploadSessionRecord {
        guard let id = req.parameters.get("uploadID", as: UUID.self) else { throw Abort(.notFound) }
        let session = try await req.store.uploadSession(id, for: resolved.link.createdBy)
        guard try session.parentID == resolved.root.requireID(), session.itemID == nil else { throw Abort(.notFound) }
        return session
    }

    @Sendable
    func putRequestChunk(req: Request) async throws -> UploadSessionDTO {
        let resolved = try await self.requestLink(req)
        let session = try await self.requestSession(req, resolved)
        guard let index = req.parameters.get("index", as: Int.self) else { throw AtticError(.badRequest, "No chunk index.") }
        let updated = try await req.store.writeChunk(session.requireID(), index: index, data: req.body.data ?? ByteBuffer(),
                                                     for: resolved.link.createdBy)
        return try SyncController.dto(updated)
    }

    @Sendable
    func commitRequestUpload(req: Request) async throws -> HTTPStatus {
        let resolved = try await self.requestLink(req)
        let session = try await self.requestSession(req, resolved)
        let body = try? req.content.decode(CommitRequestUpload.self)
        var sender = (body?.sender ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if sender.isEmpty { sender = "Someone" }
        var actor = self.owner(resolved.link)
        actor.fileRequest = try FileRequestSender(linkID: resolved.link.requireID(), name: String(sender.prefix(60)))
        _ = try await req.store.commitUpload(session.requireID(), by: actor)
        return .created
    }

    /// A name from someone else's computer, made safe: no slashes, no hidden files.
    static func safeName(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > ItemName.maxBytes { name.removeFirst() }
        return ItemName.isValid(name) && !ItemName.isIgnored(name) ? name : "File"
    }

    /// "Report.pdf", or "Report 2.pdf" and so on when that's taken.
    static func unusedName(_ name: String, in parentID: UUID, req: Request) async throws -> String {
        guard try await req.store.liveChild(named: name, in: parentID, on: req.db) != nil else { return name }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        for number in 2 ... 999 {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if try await req.store.liveChild(named: candidate, in: parentID, on: req.db) == nil { return candidate }
        }
        throw AtticError(.nameTaken, "Too many files named “\(name)”.")
    }
}
