import AtticAPI
import Fluent
import Vapor

/// Share links and shared folders, for the apps' Copy Link, Private Link and Share with….
struct ShareController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let items = routes.grouped("items", ":itemID")
        items.get("links", use: self.itemLinks)
        items.post("links", use: self.createLink)
        items.get("sharing", use: self.sharing)
        items.post("share", use: self.shareFolder)
        routes.get("links", use: self.myLinks)
        routes.delete("links", ":linkID", use: self.revokeLink)
        routes.delete("spaces", ":spaceID", "members", ":userID", use: self.removeMember)
        routes.get("people", use: self.people)
    }

    /// Everyone the caller could share a folder with: every other account that isn't disabled,
    /// people who haven't redeemed their invite yet included, by name.
    @Sendable
    func people(req: Request) async throws -> [PersonDTO] {
        let context = try req.requireAuth(.share)
        return try await UserRecord.query(on: req.db)
            .filter(\.$status != .disabled)
            .filter(\.$id != context.userID)
            .all()
            .map { try PersonDTO(id: $0.requireID(), username: $0.username, displayName: $0.displayName) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Their own folder (not the top one), or the top of a shared folder they own.
    static func canInvite(_ item: ItemRecord, _ access: SpaceAccess) -> Bool {
        guard item.kind == .folder else { return false }
        return access.kind == .shared ? item.parentID == nil && access.isOwner : item.parentID != nil
    }

    static func itemID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw AtticError.notFound() }
        return id
    }

    @Sendable
    func itemLinks(req: Request) async throws -> [ShareLinkDTO] {
        let context = try req.requireAuth(.read)
        let id = try Self.itemID(req)
        _ = try await req.store.item(id, for: context.userID)
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$itemID == id)
            .filter(\.$revokedAt == nil)
            .sort(\.$createdAt, .descending)
            .all()
            .filter { $0.isActive() }
        return try await req.sharing.dtos(links)
    }

    @Sendable
    func createLink(req: Request) async throws -> Response {
        let context = try req.requireAuth(.share)
        let body = try req.content.decode(CreateShareLinkRequest.self)
        let link = try await req.sharing.create(body, for: Self.itemID(req), by: context)
        let response = Response(status: .created)
        try await response.content.encode(req.sharing.dtos([link])[0], as: .json)
        return response
    }

    @Sendable
    func myLinks(req: Request) async throws -> [ShareLinkDTO] {
        let context = try req.requireAuth(.read)
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$createdBy == context.userID)
            .sort(\.$createdAt, .descending)
            .all()
        return try await req.sharing.dtos(links)
    }

    @Sendable
    func revokeLink(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.share)
        guard let id = req.parameters.get("linkID", as: UUID.self) else { throw AtticError.notFound("Link") }
        try await req.sharing.revoke(id, by: context)
        return .noContent
    }

    /// Who a folder is shared with and its active links: the File Info window and the
    /// iPhone share sheet.
    @Sendable
    func sharing(req: Request) async throws -> SharingInfoDTO {
        let context = try req.requireAuth(.read)
        let id = try Self.itemID(req)
        let (item, access) = try await req.store.item(id, for: context.userID)
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$itemID == id)
            .filter(\.$revokedAt == nil)
            .all()
            .filter { $0.isActive() }
        let isSharedRoot = access.kind == .shared && item.parentID == nil
        return try await SharingInfoDTO(
            spaceID: isSharedRoot ? access.spaceID : nil,
            members: isSharedRoot ? req.store.members(of: access.spaceID) : [],
            links: req.sharing.dtos(links),
            canInvite: Self.canInvite(item, access),
        )
    }

    @Sendable
    func shareFolder(req: Request) async throws -> SharingInfoDTO {
        let context = try req.requireAuth(.share)
        let body = try req.content.decode(ShareFolderRequest.self)
        let space = try await req.store.share(Self.itemID(req), with: body.username, role: body.role, by: context.actor)
        await req.accounts.audit(user: context.user, action: "folder_shared", detail: "\(space.diskName) with \(body.username)", ip: req.clientIP)
        return try await SharingInfoDTO(spaceID: space.requireID(), members: req.store.members(of: space.requireID()), links: [], canInvite: true)
    }

    @Sendable
    func removeMember(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.share)
        guard let spaceID = req.parameters.get("spaceID", as: UUID.self),
              let userID = req.parameters.get("userID", as: UUID.self)
        else { throw AtticError.notFound() }
        try await req.store.removeMember(userID, from: spaceID, by: context.actor)
        return .noContent
    }
}
