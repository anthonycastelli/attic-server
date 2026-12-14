import AtticAPI
import Fluent
import Vapor

/// Stars, Recent, comments and notifications for the apps and the web.
struct CollabController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let items = routes.grouped("items", ":itemID")
        items.put("star", use: self.star)
        items.delete("star", use: self.unstar)
        items.get("comments", use: self.comments)
        items.post("comments", use: self.addComment)
        routes.delete("comments", ":commentID", use: self.deleteComment)
        routes.get("starred", use: self.starred)
        routes.get("recent", use: self.recent)
        routes.get("notifications", use: self.notifications)
        routes.post("notifications", "read", use: self.readNotifications)
    }

    @Sendable
    func star(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth(.read)
        let item = try await req.store.setStar(ItemsController.itemID(req), starred: true, for: context.userID)
        return try await req.store.dto(item, for: context.userID)
    }

    @Sendable
    func unstar(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth(.read)
        let item = try await req.store.setStar(ItemsController.itemID(req), starred: false, for: context.userID)
        return try await req.store.dto(item, for: context.userID)
    }

    @Sendable
    func starred(req: Request) async throws -> [ItemDTO] {
        let context = try req.requireAuth(.read)
        return try await req.store.dtos(req.store.starred(for: context.userID), for: context.userID)
    }

    @Sendable
    func recent(req: Request) async throws -> [ItemDTO] {
        let context = try req.requireAuth(.read)
        let limit = min(max(req.query[Int.self, at: "limit"] ?? 50, 1), 200)
        return try await req.store.dtos(req.store.recent(for: context.userID, limit: limit), for: context.userID)
    }

    @Sendable
    func comments(req: Request) async throws -> [CommentDTO] {
        let context = try req.requireAuth(.read)
        return try await req.store.comments(on: ItemsController.itemID(req), for: context.userID)
    }

    @Sendable
    func addComment(req: Request) async throws -> Response {
        let context = try req.requireAuth(.write)
        let body = try req.content.decode(CreateCommentRequest.self)
        let itemID = try ItemsController.itemID(req)
        let comment = try await req.store.addComment(body.body, on: itemID, by: context.userID)
        let all = try await req.store.comments(on: itemID, for: context.userID)
        guard let dto = all.first(where: { $0.id == comment.id }) else { throw AtticError.notFound("Comment") }
        let response = Response(status: .created)
        try response.content.encode(dto, as: .json)
        return response
    }

    @Sendable
    func deleteComment(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.write)
        guard let id = req.parameters.get("commentID", as: UUID.self) else { throw AtticError.notFound("Comment") }
        try await req.store.deleteComment(id, by: context.userID)
        return .noContent
    }

    @Sendable
    func notifications(req: Request) async throws -> NotificationsPage {
        let context = try req.requireAuth(.read)
        return try await req.store.notifications(for: context.userID)
    }

    @Sendable
    func readNotifications(req: Request) async throws -> NotificationsPage {
        let context = try req.requireAuth(.read)
        let body = try req.content.decode(ReadNotificationsRequest.self)
        try await req.store.markNotificationsRead(body.ids, for: context.userID)
        return try await req.store.notifications(for: context.userID)
    }
}
