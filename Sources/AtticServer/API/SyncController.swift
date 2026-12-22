import AtticAPI
import Fluent
import Vapor

struct SyncController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let changes = routes.grouped("changes")
        changes.get(use: self.changes)
        changes.get("wait", use: self.wait)

        let uploads = routes.grouped("uploads")
        uploads.post(use: self.createUpload)
        uploads.get(":uploadID", use: self.uploadStatus)
        uploads.on(.PUT, ":uploadID", "chunks", ":index", body: .collect(maxSize: "9mb"), use: self.putChunk)
        uploads.post(":uploadID", "commit", use: self.commit)
        uploads.delete(":uploadID", use: self.cancel)
    }

    /// `since` omitted: just the current anchor, for a client starting from a full listing.
    @Sendable
    func changes(req: Request) async throws -> ChangesResponse {
        let context = try req.requireAuth()
        guard let since = req.query[Int64.self, at: "since"] else {
            return try await ChangesResponse(items: [], deletedIDs: [], anchor: req.store.latestSeq(), hasMore: false)
        }
        let limit = min(max(req.query[Int.self, at: "limit"] ?? 500, 1), 1000)
        return try await req.store.changes(since: since, for: context.userID, limit: limit)
    }

    /// Long-polls up to 60 s (or `timeout`) for anything new after `since`. The anchor moves
    /// for any change on the server, so a client checks `/changes` before signalling.
    @Sendable
    func wait(req: Request) async throws -> ChangesWaitResponse {
        _ = try req.requireAuth()
        let since = req.query[Int64.self, at: "since"] ?? 0
        let timeout = min(max(req.query[Int.self, at: "timeout"] ?? 60, 1), 60)
        let current = try await req.store.latestSeq()
        // Ahead of the server: a backup was restored. Say so now, and `/changes` says to start over.
        if since > current { return ChangesWaitResponse(changed: true, anchor: current) }
        let latest = await req.application.changeNotifier.wait(after: since, current: current, timeout: .seconds(timeout))
        return ChangesWaitResponse(changed: latest > since, anchor: latest)
    }

    static func uploadID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("uploadID", as: UUID.self) else { throw AtticError.notFound("Upload") }
        return id
    }

    static func dto(_ session: UploadSessionRecord) throws -> UploadSessionDTO {
        try UploadSessionDTO(
            id: session.requireID(),
            chunkSize: session.chunkSize,
            chunkCount: session.chunkCount,
            receivedChunks: session.receivedChunks.sorted(),
            expiresAt: session.expiresAt,
        )
    }

    @Sendable
    func createUpload(req: Request) async throws -> Response {
        let context = try req.requireAuth(.write)
        let session = try await req.store.createUpload(req.content.decode(CreateUploadRequest.self), by: context.actor)
        let response = Response(status: .created)
        try response.content.encode(Self.dto(session), as: .json)
        return response
    }

    @Sendable
    func uploadStatus(req: Request) async throws -> UploadSessionDTO {
        let context = try req.requireAuth(.write)
        return try await Self.dto(req.store.uploadSession(Self.uploadID(req), for: context.userID))
    }

    @Sendable
    func putChunk(req: Request) async throws -> UploadSessionDTO {
        let context = try req.requireAuth(.write)
        guard let index = req.parameters.get("index", as: Int.self) else { throw AtticError(.badRequest, "No chunk index.") }
        let body = req.body.data ?? ByteBuffer()
        let session = try await req.store.writeChunk(Self.uploadID(req), index: index, data: body, for: context.userID)
        return try Self.dto(session)
    }

    @Sendable
    func commit(req: Request) async throws -> ItemDTO {
        let context = try req.requireAuth(.write)
        let item = try await req.store.commitUpload(Self.uploadID(req), by: context.actor)
        return try await req.store.dto(item, for: context.userID)
    }

    @Sendable
    func cancel(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.write)
        try await req.store.cancelUpload(Self.uploadID(req), for: context.userID)
        return .noContent
    }
}
