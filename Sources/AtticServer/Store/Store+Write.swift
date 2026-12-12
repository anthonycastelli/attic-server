import AtticAPI
import Crypto
import Foundation
import NIOCore

extension Store {
    /// Writes a whole file through the normal upload path (chunks, hashing, versions and
    /// quotas), for small files the server creates itself: MCP writes and the dev seed.
    func writeFile(_ content: Data, named name: String, in parentID: UUID, replacing existing: ItemRecord? = nil, by actor: Actor) async throws -> ItemRecord {
        let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        let request = try CreateUploadRequest(
            itemID: existing?.requireID(),
            parentID: existing == nil ? parentID : nil,
            name: existing == nil ? name : nil,
            size: Int64(content.count),
            sha256: hash,
            baseContentVersion: existing?.contentVersion,
        )
        let session = try await self.createUpload(request, by: actor)
        let sessionID = try session.requireID()
        var index = 0
        var offset = 0
        repeat {
            let end = min(offset + session.chunkSize, content.count)
            _ = try await self.writeChunk(sessionID, index: index, data: ByteBuffer(data: content[offset ..< end]), for: actor.userID)
            index += 1
            offset = end
        } while offset < content.count
        return try await self.commitUpload(sessionID, by: actor)
    }
}
