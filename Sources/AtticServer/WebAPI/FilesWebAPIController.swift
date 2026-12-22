import AtticAPI
import Fluent
import Vapor

/// The web app's files pages: browsing, a file's page, search, starred, recent, activity, links, trash, rewind and storage.
///
/// Registered under `/api/v1`; routes go under `web/` unless the apps' API already has
/// what the page needs. Cookie-signed changes need `X-Attic-Web` (the web app always sends it).
/// Changes (uploads, rename, move, delete, stars, links, sharing, comments, rewinding) go
/// through the apps' API; these only gather what each page shows.
struct FilesWebAPIController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let web = routes.grouped("web")
        web.get("browse", use: self.browseRoot)
        web.get("browse", ":itemID", use: self.browse)
        web.get("search", use: self.search)
        web.get("starred", use: self.starred)
        web.get("recent", use: self.recent)
        web.get("activity", use: self.activity)
        web.get("links", use: self.links)
        web.get("trash", use: self.trash)
        web.get("deleted", ":itemID", use: self.deleted)
        web.get("rewind", ":itemID", use: self.rewind)
        web.get("storage", use: self.storage)
    }

    /// Open Graph tags put into the app's page for addresses that need them before any
    /// script runs. Checked in order; the first that answers wins.
    static let headProviders: [SPA.HeadProvider] = []

    /// An answer that isn't kept: what a page shows changes with every edit.
    static func json(_ value: some Encodable) throws -> Response {
        let response = Response(status: .ok)
        try response.content.encode(value, as: .json)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    static func itemID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw AtticError.notFound() }
        return id
    }

    /// The folders above an item, for the breadcrumb trail, as this user sees them.
    static func crumbs(for dto: ItemDTO, userID: UUID, req: Request) async throws -> [FilesWeb.Crumb] {
        var crumbs: [FilesWeb.Crumb] = []
        var parentID = dto.parentID
        while let id = parentID, crumbs.count < 50 {
            let (parent, _) = try await req.store.item(id, for: userID)
            let parentDTO = try await req.store.dto(parent, for: userID)
            crumbs.insert(FilesWeb.Crumb(id: id, name: parentDTO.parentID == nil ? "My Attic" : parentDTO.name), at: 0)
            parentID = parentDTO.parentID
        }
        return crumbs
    }

    static func displayName(_ dto: ItemDTO) -> String {
        dto.parentID == nil ? "My Attic" : dto.name
    }

    // MARK: Browsing

    @Sendable
    func browseRoot(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let user = try await req.accounts.userDTO(context.user)
        guard let root = user.rootItemID else { throw AtticError.notFound() }
        return try await Self.json(self.page(root, context: context, req: req))
    }

    @Sendable
    func browse(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        return try await Self.json(self.page(Self.itemID(req), context: context, req: req))
    }

    private func page(_ id: UUID, context: AuthContext, req: Request) async throws -> FilesWeb.ItemPage {
        let settings = try await req.settings.current()
        let (item, _) = try await req.store.item(id, for: context.userID)
        let dto = try await req.store.dto(item, for: context.userID)
        let crumbs = try await Self.crumbs(for: dto, userID: context.userID, req: req)
        if dto.kind != .folder {
            let file = try await self.file(dto, record: item, crumbs: crumbs, context: context, timeZone: settings.timeZone, req: req)
            return FilesWeb.ItemPage(kind: "file", title: dto.name, crumbs: crumbs, folder: nil, file: file)
        }

        var children: [ItemDTO] = []
        var cursor: String?
        repeat {
            let page = try await ItemsController().children(req: Self.childRequest(req, id: id, cursor: cursor))
            children += page.items
            cursor = page.nextCursor
        } while cursor != nil && children.count < 5000
        children.sort { ($0.kind == .folder ? 0 : 1, $0.name.lowercased()) < ($1.kind == .folder ? 0 : 1, $1.name.lowercased()) }
        let total = children.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) }
        let name = Self.displayName(dto)
        let folder = FilesWeb.Folder(
            id: dto.id,
            name: name,
            canWrite: dto.capabilities.canWrite,
            canShareWith: FilesWeb.canShareWith(dto),
            canRequestFiles: dto.parentID != nil && dto.capabilities.canShare && dto.capabilities.canWrite,
            summary: "\(children.count) items · \(Web.size(total))",
            items: children.map { FilesWeb.row($0, timeZone: settings.timeZone) },
        )
        return FilesWeb.ItemPage(kind: "folder", title: name, crumbs: crumbs, folder: folder, file: nil)
    }

    /// Reuses the API's listing, which also adds shared folders to the top level.
    private static func childRequest(_ req: Request, id: UUID, cursor: String?) -> Request {
        let child = Request(application: req.application, method: .GET, url: URI(path: "/"), on: req.eventLoop)
        child.authContext = req.authContext
        child.parameters.set("itemID", to: id.uuidString)
        if let cursor { try? child.query.encode(["cursor": cursor, "limit": "1000"]) } else { try? child.query.encode(["limit": "1000"]) }
        return child
    }

    /// A file's own page: its preview and details, links, comments and versions.
    private func file(_ dto: ItemDTO, record: ItemRecord, crumbs: [FilesWeb.Crumb], context: AuthContext,
                      timeZone: String, req: Request) async throws -> FilesWeb.File
    {
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$itemID == dto.id)
            .filter(\.$revokedAt == nil)
            .all()
            .filter { $0.isActive() }
        let linkDTOs = try await req.sharing.dtos(links)
        let versions = try await req.store.versions(of: dto.id, for: context.userID)
        let comments = try await req.store.comments(on: dto.id, for: context.userID)
        let preview = try await FilePreview.make(
            name: dto.name,
            size: dto.size,
            createdAt: dto.createdAt,
            modifiedAt: dto.modifiedAt,
            path: req.store.path(of: record),
            // The version makes a replaced file load again instead of showing the old one.
            inlineHref: "/view/\(dto.id.uuidString)?v=\(dto.contentVersion)",
            downloadHref: "/download/\(dto.id.uuidString)",
            timeZone: timeZone,
            extra: versions.isEmpty ? [] : [FilePreview.Detail(label: "Versions", value: "\(versions.count + 1)")],
        )
        let item = FilesWeb.FileItem(
            id: dto.id,
            parentID: dto.parentID,
            name: dto.name,
            size: Web.size(dto.size),
            modified: Web.date(dto.modifiedAt, timeZone: timeZone),
            canShare: dto.capabilities.canShare,
            canRename: dto.capabilities.canRename,
            canDelete: dto.capabilities.canDelete,
            canWrite: dto.capabilities.canWrite,
            isStarred: dto.isStarred ?? false,
        )
        return FilesWeb.File(
            item: item,
            preview: preview,
            links: linkDTOs.map { FilesWeb.Link(id: $0.id, url: $0.url.absoluteString, summary: WebController.linkSummary($0)) },
            comments: comments.map { comment in
                FilesWeb.Comment(id: comment.id, author: comment.authorName, initials: Web.initials(comment.authorName),
                                 when: Web.relative(comment.createdAt), body: comment.body, canDelete: comment.canDelete)
            },
            versions: versions.map {
                FilesWeb.Version(number: $0.contentVersion, date: Web.date($0.createdAt, timeZone: timeZone), size: Web.size($0.size))
            },
            backHref: crumbs.last?.id.map { "/browse/\($0.uuidString)" } ?? "/browse",
        )
    }

    // MARK: Search, Starred and Recent

    @Sendable
    func search(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let text = req.query[String.self, at: "q"] ?? ""
        let hits = try await req.store.searchHits(SearchQuery(text: text), for: context.userID)
        var dtos = try await req.store.dtos(hits.map(\.item), for: context.userID)
        let snippets = Dictionary(hits.compactMap { hit in hit.item.id.map { ($0, hit.snippet) } }) { first, _ in first }
        for index in dtos.indices { dtos[index].snippet = snippets[dtos[index].id] ?? nil }
        return try Self.json(FilesWeb.ItemList(
            heading: "Search for “\(text)”",
            summary: "\(dtos.count) results",
            items: dtos.map { FilesWeb.row($0, timeZone: settings.timeZone) },
            rootID: user.rootItemID,
        ))
    }

    private func itemList(_ req: Request, heading: String, empty: String,
                          load: (UUID) async throws -> [ItemRecord]) async throws -> Response
    {
        let context = try req.requireAuth()
        let settings = try await req.settings.current()
        let dtos = try await req.store.dtos(load(context.userID), for: context.userID)
        return try Self.json(FilesWeb.ItemList(
            heading: heading,
            summary: dtos.isEmpty ? empty : WebController.count(dtos.count, "item", "items"),
            items: dtos.map { FilesWeb.row($0, timeZone: settings.timeZone) },
            rootID: nil,
        ))
    }

    @Sendable
    func starred(req: Request) async throws -> Response {
        try await self.itemList(req, heading: "Starred", empty: "Star files and folders to keep them here.") { userID in
            try await req.store.starred(for: userID)
        }
    }

    @Sendable
    func recent(req: Request) async throws -> Response {
        try await self.itemList(req, heading: "Recent", empty: "Files you and others change show up here.") { userID in
            try await req.store.recent(for: userID)
        }
    }

    // MARK: Activity, links and trash

    /// Notifications, newest first. Opening the page marks them read.
    @Sendable
    func activity(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let settings = try await req.settings.current()
        let page = try await req.store.notifications(for: context.userID)
        try await req.store.markNotificationsRead(nil, for: context.userID)
        return try Self.json(page.notifications.map { note in
            FilesWeb.ActivityRow(
                id: note.id,
                text: note.text,
                path: note.itemPath,
                unread: note.readAt == nil,
                when: Web.date(note.createdAt, timeZone: settings.timeZone),
                href: note.itemID.map { "/browse/\($0.uuidString)" },
            )
        })
    }

    @Sendable
    func links(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$createdBy == context.userID)
            .filter(\.$revokedAt == nil)
            .sort(\.$createdAt, .descending)
            .all()
            .filter { $0.isActive() }
        let dtos = try await req.sharing.dtos(links)
        return try Self.json(dtos.map { link in
            FilesWeb.LinkRow(id: link.id, itemID: link.itemID, itemName: link.itemName, url: link.url.absoluteString,
                             summary: WebController.linkSummary(link))
        })
    }

    static func trashRow(_ entry: ItemRecord, timeZone: String) throws -> FilesWeb.TrashRow {
        try FilesWeb.TrashRow(
            id: entry.requireID(),
            name: entry.name,
            deleted: entry.deletedAt.map { Web.date($0, timeZone: timeZone) } ?? "",
            size: entry.kind == .folder ? "—" : Web.size(entry.size),
        )
    }

    @Sendable
    func trash(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let settings = try await req.settings.current()
        let entries = try await req.store.trashEntries(for: context.userID)
        let rows = try entries.map { try Self.trashRow($0, timeZone: settings.timeZone) }
        return try Self.json(FilesWeb.Trash(trashDays: settings.trashDays, rows: rows))
    }

    /// What was deleted from one folder, to restore in place.
    @Sendable
    func deleted(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let id = try Self.itemID(req)
        let settings = try await req.settings.current()
        let (folder, _) = try await req.store.item(id, for: context.userID)
        let entries = try await req.store.deletedItems(in: id, for: context.userID)
        let rows = try entries.map { try Self.trashRow($0, timeZone: settings.timeZone) }
        return try Self.json(FilesWeb.Deleted(
            id: id, name: folder.parentID == nil ? "My Attic" : folder.name, trashDays: settings.trashDays, rows: rows,
        ))
    }

    /// The folder to put back as it was. Only folders this person may change.
    @Sendable
    func rewind(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let id = try Self.itemID(req)
        let settings = try await req.settings.current()
        let dto = try await req.store.dto(req.store.item(id, for: context.userID).0, for: context.userID)
        guard dto.kind == .folder, dto.capabilities.canWrite else { throw AtticError.notFound() }
        let name = Self.displayName(dto)
        var crumbs = try await Self.crumbs(for: dto, userID: context.userID, req: req)
        crumbs.append(FilesWeb.Crumb(id: dto.id, name: name))
        return try Self.json(FilesWeb.Rewind(id: dto.id, name: name, crumbs: crumbs, trashDays: settings.trashDays))
    }

    // MARK: Storage

    /// Where someone's space went, and what they could clear out.
    @Sendable
    func storage(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let settings = try await req.settings.current()
        let zone = settings.timeZone
        let report = try await req.store.spaceReport(for: context.userID)

        // The bar: each kind, then versions and the trash, against the quota (or what's used).
        let whole = Double(max(report.quotaBytes ?? report.usedBytes, report.usedBytes, 1))
        var segments = report.categories.map {
            FilesWeb.Segment(label: FilesWeb.storageLabel($0.kind), size: Web.size($0.bytes),
                             percent: Double($0.bytes) / whole * 100, style: $0.kind.rawValue)
        }
        if report.versionsBytes > 0 {
            segments.append(FilesWeb.Segment(label: "Earlier versions", size: Web.size(report.versionsBytes),
                                             percent: Double(report.versionsBytes) / whole * 100, style: "versions"))
        }
        if report.trashBytes > 0 {
            segments.append(FilesWeb.Segment(label: "Trash", size: Web.size(report.trashBytes),
                                             percent: Double(report.trashBytes) / whole * 100, style: "trash"))
        }

        func row(_ file: StorageFile) -> FilesWeb.StorageRow {
            let item = file.item
            return FilesWeb.StorageRow(
                id: item.id,
                name: item.name,
                folder: file.folder.isEmpty ? "My Attic" : file.folder,
                size: Web.size(item.size),
                modified: Web.date(item.modifiedAt, timeZone: zone),
                href: "/item/\(item.id.uuidString)",
                folderHref: item.parentID.map { "/browse/\($0.uuidString)" },
                icon: Web.icon(item.kind, name: item.name),
                thumb: FilesWeb.thumb(item, size: .small),
            )
        }

        var summary = "\(Web.size(report.usedBytes)) used"
        if let quota = report.quotaBytes { summary += " of \(Web.size(quota))" }
        let duplicates = report.duplicates.map {
            FilesWeb.StorageGroup(size: Web.size($0.size), extra: Web.size($0.extraBytes), files: $0.files.map(row))
        }
        return try Self.json(FilesWeb.Storage(
            summary: summary,
            segments: segments,
            largest: report.largest.map(row),
            duplicates: duplicates,
            duplicateTotal: Web.size(report.duplicateBytes),
            oldVideos: report.oldVideos.map(row),
            trash: report.trashBytes > 0 ? Web.size(report.trashBytes) : nil,
            versions: report.versionsBytes > 0 ? Web.size(report.versionsBytes) : nil,
            trashDays: settings.trashDays,
        ))
    }
}
