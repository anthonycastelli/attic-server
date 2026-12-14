import AtticAPI
import Fluent
import Foundation

extension Store {
    /// Turns index rows into what one user sees: their capabilities, the shared-folder
    /// mount point and link badges.
    func dtos(_ items: [ItemRecord], for userID: UUID, on db: (any Database)? = nil) async throws -> [ItemDTO] {
        let db = db ?? self.database
        guard !items.isEmpty else { return [] }
        let spaces = try await self.accessibleSpaces(for: userID, on: db)
        let personalRoot = spaces.first { $0.kind == .personal && $0.isOwner }?.rootItemID
        let ids = items.compactMap(\.id)
        let now = Date()
        let linked = try await Set(
            ShareLinkRecord.query(on: db)
                .filter(\.$itemID ~~ ids)
                .filter(\.$revokedAt == nil)
                .all()
                .filter { $0.isActive(at: now) }
                .map(\.itemID),
        )
        let starred = try await self.starredIDs(ids, for: userID, on: db)
        return try items.compactMap { item in
            guard let access = spaces.first(where: { $0.spaceID == item.spaceID }) else { return nil }
            let id = try item.requireID()
            var dto = try self.dto(item, access: access, personalRoot: personalRoot, hasLink: linked.contains(id))
            dto.isStarred = starred.contains(id)
            return dto
        }
    }

    func dto(_ item: ItemRecord, for userID: UUID, on db: (any Database)? = nil) async throws -> ItemDTO {
        guard let dto = try await self.dtos([item], for: userID, on: db).first else { throw AtticError.notFound() }
        return dto
    }

    func dto(_ item: ItemRecord, access: SpaceAccess, personalRoot: UUID?, hasLink: Bool) throws -> ItemDTO {
        let id = try item.requireID()
        let isSpaceRoot = item.parentID == nil
        var parentID = item.parentID
        var name = item.name
        if isSpaceRoot, access.kind == .shared {
            // Shared folders appear inside each member's own Attic.
            parentID = personalRoot
            name = access.diskName
        }
        var capabilities: ItemCapabilities
        if access.canWrite {
            capabilities = .all
            if isSpaceRoot {
                // A member can leave a shared folder but not rename or delete it for everyone.
                capabilities.canRename = access.isOwner && access.kind == .shared
                capabilities.canDelete = access.kind == .shared
            }
        } else {
            capabilities = .readOnly
        }
        return ItemDTO(
            id: id,
            parentID: parentID,
            spaceID: item.spaceID,
            name: name,
            kind: item.kind,
            size: item.size,
            contentVersion: item.contentVersion,
            metadataVersion: item.metadataVersion,
            contentHash: item.contentHash,
            createdAt: item.createdAt,
            modifiedAt: item.modifiedAt,
            capabilities: capabilities,
            isShared: access.kind == .shared,
            hasActiveLink: hasLink,
        )
    }
}
