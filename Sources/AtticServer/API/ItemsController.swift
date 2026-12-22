import AtticAPI
import Fluent
import Vapor

struct ItemsController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let items = routes.grouped("items")
        items.post(use: self.createFolder)
        items.get(":itemID", use: self.get)
        items.patch(":itemID", use: self.update)
        items.delete(":itemID", use: self.delete)
        items.get(":itemID", "children", use: self.children)
        items.get(":itemID", "content", use: self.content)
        items.get(":itemID", "thumbnail", use: self.thumbnail)
        items.get(":itemID", "deleted", use: self.deletedItems)
        items.post(":itemID", "rewind", use: self.rewind)
        items.get(":itemID", "versions", use: self.versions)
        items.get(":itemID", "versions", ":version", "content", use: self.versionContent)
        items.post(":itemID", "versions", ":version", "restore", use: self.restoreVersion)
        routes.get("search", use: self.search)
        routes.get("index", use: self.index)
        routes.get("me", "storage", use: self.spaceReport)

        let trash = routes.grouped("trash")
        trash.get(use: self.trash)
        trash.post(":itemID", "restore", use: self.restore)
        trash.delete(":itemID", use: self.emptyOne)
        trash.delete(use: self.emptyAll)
    }

    static func itemID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw AtticError.notFound() }
        return id
    }

    @Sendable
    func get(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth()
        let (item, _) = try await req.store.item(Self.itemID(req), for: context.userID)
        return try await req.store.dto(item, for: context.userID)
    }

    @Sendable
    func children(req: Request) async throws -> ChildrenPage {
        let context = try req.requireAuth()
        let id = try Self.itemID(req)
        let (item, _) = try await req.store.item(id, for: context.userID)
        guard item.kind == .folder else { throw AtticError(.badRequest, "Only folders have children.") }
        let limit = min(max(req.query[Int.self, at: "limit"] ?? 500, 1), 1000)
        let cursor = req.query[String.self, at: "cursor"]
        var (children, next) = try await req.store.children(of: id, after: cursor, limit: limit)
        // The user's own top folder also shows the shared folders they belong to.
        var extras: [ItemRecord] = []
        if item.parentID == nil, cursor == nil {
            let spaces = try await req.store.accessibleSpaces(for: context.userID)
            if spaces.contains(where: { $0.kind == .personal && $0.isOwner && $0.rootItemID == id }) {
                let roots = spaces.filter { $0.kind == .shared }.compactMap(\.rootItemID)
                extras = try await ItemRecord.query(on: req.db).filter(\.$id ~~ roots).all()
            }
        }
        children.append(contentsOf: extras)
        if children.count > limit { next = next ?? children.last?.name }
        return try await ChildrenPage(items: req.store.dtos(children, for: context.userID), nextCursor: next)
    }

    @Sendable
    func createFolder(req: Request) async throws -> Response {
        let context = try req.requireAuth(.write)
        let body = try req.content.decode(CreateFolderRequest.self)
        let item = try await req.store.createFolder(name: body.name, in: body.parentID, by: context.actor)
        let response = Response(status: .created)
        try await response.content.encode(req.store.dto(item, for: context.userID), as: .json)
        return response
    }

    @Sendable
    func update(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth(.write)
        let body = try req.content.decode(UpdateItemRequest.self)
        let item = try await req.store.update(
            Self.itemID(req),
            name: body.name,
            parentID: body.parentID,
            baseMetadataVersion: body.baseMetadataVersion,
            by: context.actor,
        )
        return try await req.store.dto(item, for: context.userID)
    }

    /// Moves to the trash; leaving a shared folder for a member.
    @Sendable
    func delete(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.write)
        let id = try Self.itemID(req)
        let (item, access) = try await req.store.item(id, for: context.userID)
        if item.parentID == nil, access.kind == .shared, !access.isOwner {
            try await req.store.leaveSharedFolder(spaceID: access.spaceID, userID: context.userID)
            return .noContent
        }
        if item.parentID == nil, access.kind == .shared, access.isOwner {
            try await req.store.unshareAndTrash(spaceID: access.spaceID, by: context.actor)
            return .noContent
        }
        try await req.store.trash(id, baseVersion: req.query[Int64.self, at: "baseVersion"], by: context.actor)
        return .noContent
    }

    /// Streams a file. Range requests work, so downloads resume and media seeks.
    @Sendable
    func content(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let (item, _) = try await req.store.item(Self.itemID(req), for: context.userID)
        guard item.kind == .file else { throw AtticError(.badRequest, "Only files have content.") }
        let path = try await req.store.path(of: item)
        let response = try await req.fileio.asyncStreamFile(at: path, mediaType: .binary)
        response.headers.replaceOrAdd(name: "X-Attic-Content-Version", value: String(item.contentVersion))
        return response
    }

    /// A small JPEG of a photo, video, PDF or song cover; 404 when there's none.
    @Sendable
    func thumbnail(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let (item, _) = try await req.store.item(Self.itemID(req), for: context.userID)
        return try await Thumbnails.response(for: item, req: req)
    }

    @Sendable
    func versions(req: Request) async throws -> [VersionDTO] {
        let context = try req.requireAuth()
        return try await req.store.versions(of: Self.itemID(req), for: context.userID).map {
            VersionDTO(contentVersion: $0.contentVersion, size: $0.size, contentHash: $0.contentHash, createdAt: $0.createdAt)
        }
    }

    @Sendable
    func versionContent(req: Request) async throws -> Response {
        let context = try req.requireAuth()
        let id = try Self.itemID(req)
        guard let version = req.parameters.get("version", as: Int64.self) else { throw AtticError.notFound("Version") }
        guard try await req.store.versions(of: id, for: context.userID).contains(where: { $0.contentVersion == version })
        else { throw AtticError.notFound("Version") }
        return try await req.fileio.asyncStreamFile(at: req.store.versionPath(id, version), mediaType: .binary)
    }

    @Sendable
    func restoreVersion(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth(.write)
        guard let version = req.parameters.get("version", as: Int64.self) else { throw AtticError.notFound("Version") }
        let item = try await req.store.restoreVersion(Self.itemID(req), version: version, by: context.actor)
        return try await req.store.dto(item, for: context.userID)
    }

    @Sendable
    func search(req: Request) async throws -> [ItemDTO] {
        let context = try req.requireAuth()
        let query = SearchQuery(
            text: req.query[String.self, at: "q"] ?? "",
            kind: req.query[String.self, at: "kind"].flatMap(ItemKind.init(rawValue:)),
            type: req.query[String.self, at: "type"].flatMap(FileType.init(rawValue:)),
            modifiedAfter: req.query[String.self, at: "after"].flatMap(AtticJSON.parse),
            modifiedBefore: req.query[String.self, at: "before"].flatMap(AtticJSON.parse),
            minSize: req.query[Int64.self, at: "minSize"],
            maxSize: req.query[Int64.self, at: "maxSize"],
            limit: min(max(req.query[Int.self, at: "limit"] ?? 100, 1), 500),
        )
        let hits = try await req.store.searchHits(query, for: context.userID)
        var dtos = try await req.store.dtos(hits.map(\.item), for: context.userID)
        let snippets = Dictionary(hits.compactMap { hit in hit.item.id.map { ($0, hit.snippet) } }) { first, _ in first }
        for index in dtos.indices { dtos[index].snippet = snippets[dtos[index].id] ?? nil }
        return dtos
    }

    /// Every item, by ID, for Spotlight. `cursor` is the last ID of the page before.
    @Sendable
    func index(req: Request) async throws -> ChildrenPage {
        let context = try req.requireAuth()
        let limit = min(max(req.query[Int.self, at: "limit"] ?? 500, 1), 1000)
        let cursor = req.query[String.self, at: "cursor"].flatMap(UUID.init(uuidString:))
        return try await req.store.index(for: context.userID, after: cursor, limit: limit)
    }

    @Sendable
    func spaceReport(req: Request) async throws -> SpaceReport {
        let context = try req.requireAuth()
        return try await req.store.spaceReport(for: context.userID)
    }

    // MARK: - Recovery

    @Sendable
    func deletedItems(req: Request) async throws -> [TrashEntryDTO] {
        let context = try req.requireAuth()
        return try await req.store.deletedItems(in: Self.itemID(req), for: context.userID).map(Self.trashEntry)
    }

    @Sendable
    func rewind(req: Request) async throws -> RewindPlan {
        let body = try req.content.decode(RewindRequest.self)
        let context = try req.requireAuth(body.dryRun ? .read : .write)
        return try await req.store.rewind(Self.itemID(req), to: body.date, dryRun: body.dryRun, by: context.actor)
    }

    static func trashEntry(_ item: ItemRecord) throws -> TrashEntryDTO {
        try TrashEntryDTO(
            id: item.requireID(),
            name: item.name,
            kind: item.kind,
            size: item.size,
            originalParentID: item.originalParentID,
            deletedAt: item.deletedAt ?? Date(),
        )
    }

    // MARK: - Trash

    @Sendable
    func trash(req: Request) async throws -> [TrashEntryDTO] {
        let context = try req.requireAuth()
        return try await req.store.trashEntries(for: context.userID).map(Self.trashEntry)
    }

    @Sendable
    func restore(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth(.write)
        let item = try await req.store.restore(Self.itemID(req), by: context.actor)
        return try await req.store.dto(item, for: context.userID)
    }

    @Sendable
    func emptyOne(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.write)
        try await req.store.emptyTrash(Self.itemID(req), by: context.actor)
        return .noContent
    }

    @Sendable
    func emptyAll(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.write)
        try await req.store.emptyTrash(nil, by: context.actor)
        return .noContent
    }
}
