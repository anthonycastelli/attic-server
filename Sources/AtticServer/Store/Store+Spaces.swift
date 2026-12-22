import AtticAPI
import Fluent
import Foundation

extension Store {
    /// Turns a folder in the owner's own space into a shared folder and invites a member.
    /// The folder moves to `/data/shared/<name>` and appears in the top of each member's
    /// Attic, as Dropbox mounts shared folders.
    func share(_ itemID: UUID, with username: String, role: SpaceRole, by actor: Actor) async throws -> SpaceRecord {
        let space = try await self.exclusive {
            try await self.database.writeTransaction { db -> SpaceRecord in
                let (item, access) = try await self.item(itemID, for: actor.userID, on: db)
                guard item.kind == .folder else { throw AtticError(.badRequest, "Only folders can be shared.") }
                guard let invitee = try await UserRecord.query(on: db)
                    .filter(\.$username == Accounts.normalizedUsername(username))
                    .first(),
                    invitee.status != .disabled
                else { throw AtticError.notFound("User") }
                let inviteeID = try invitee.requireID()

                let space: SpaceRecord
                if access.kind == .shared {
                    guard item.parentID == nil, access.isOwner else {
                        throw AtticError(.forbidden, "Only the owner of a shared folder can invite people.")
                    }
                    guard let existing = try await SpaceRecord.find(access.spaceID, on: db) else { throw AtticError.notFound() }
                    space = existing
                } else {
                    guard item.parentID != nil else { throw AtticError(.badRequest, "Your top folder can't be shared.") }
                    space = try await self.convertToSharedSpace(item, ownerID: actor.userID, on: db)
                }
                let spaceID = try space.requireID()
                guard inviteeID != space.$owner.id else { return space }
                if let membership = try await SpaceMemberRecord.query(on: db)
                    .filter(\.$space.$id == spaceID)
                    .filter(\.$user.$id == inviteeID)
                    .first()
                {
                    membership.role = role
                    try await membership.update(on: db)
                } else {
                    try await SpaceMemberRecord(spaceID: spaceID, userID: inviteeID, role: role).create(on: db)
                }
                // The new member's apps learn the whole folder from the change feed.
                if let rootID = space.rootItemID, let root = try await ItemRecord.find(rootID, on: db) {
                    for node in try await self.subtree(of: root, on: db) {
                        try await self.recordChange(node, .upsert, forUser: inviteeID, on: db)
                    }
                }
                return space
            }
        }
        await self.didCommitChanges()
        return space
    }

    private func convertToSharedSpace(_ item: ItemRecord, ownerID: UUID, on db: any Database) async throws -> SpaceRecord {
        var diskName = item.name
        var attempt = 2
        while try await SpaceRecord.query(on: db).filter(\.$kind == .shared).filter(\.$diskName == diskName).first() != nil
            || DiskIO.exists(self.config.sharedPath + "/" + diskName)
        {
            diskName = "\(item.name) \(attempt)"
            attempt += 1
        }
        let from = try await self.path(of: item, on: db)
        let oldSpaceID = item.spaceID
        let subtree = try await self.subtree(of: item, on: db)
        let space = SpaceRecord(kind: .shared, ownerID: ownerID, diskName: diskName)
        space.rootItemID = try item.requireID()
        try await space.create(on: db)
        let spaceID = try space.requireID()
        try DiskIO.rename(from, self.config.sharedPath + "/" + diskName)
        for node in subtree {
            try await ChangeRecord(spaceID: oldSpaceID, itemID: node.requireID(), op: .delete).create(on: db)
            node.spaceID = spaceID
            if node.id == item.id {
                node.parentID = nil
                node.name = diskName
                node.metadataVersion += 1
            }
            try await node.save(on: db)
            try await self.recordChange(node, .upsert, on: db)
        }
        try await VersionRecord.query(on: db)
            .filter(\.$itemID ~~ subtree.compactMap(\.id))
            .set(\.$spaceID, to: spaceID)
            .update()
        return space
    }

    func members(of spaceID: UUID, on db: (any Database)? = nil) async throws -> [SpaceMemberDTO] {
        let db = db ?? self.database
        guard let space = try await SpaceRecord.query(on: db).filter(\.$id == spaceID).with(\.$owner).first() else {
            throw AtticError.notFound("Space")
        }
        var result = try [SpaceMemberDTO(
            userID: space.owner.requireID(),
            username: space.owner.username,
            displayName: space.owner.displayName,
            role: .editor,
            isOwner: true,
        )]
        let members = try await SpaceMemberRecord.query(on: db).filter(\.$space.$id == spaceID).with(\.$user).all()
        for member in members {
            try result.append(SpaceMemberDTO(
                userID: member.user.requireID(),
                username: member.user.username,
                displayName: member.user.displayName,
                role: member.role,
                isOwner: false,
            ))
        }
        return result
    }

    /// Removes a member; the folder disappears from their Attic.
    func removeMember(_ userID: UUID, from spaceID: UUID, by actor: Actor) async throws {
        guard let space = try await SpaceRecord.find(spaceID, on: self.database) else { throw AtticError.notFound() }
        guard space.$owner.id == actor.userID || userID == actor.userID else { throw AtticError.forbidden }
        try await self.leaveSharedFolder(spaceID: spaceID, userID: userID)
    }

    func leaveSharedFolder(spaceID: UUID, userID: UUID) async throws {
        try await self.exclusive {
            try await self.database.writeTransaction { db in
                try await SpaceMemberRecord.query(on: db)
                    .filter(\.$space.$id == spaceID)
                    .filter(\.$user.$id == userID)
                    .delete()
                guard let space = try await SpaceRecord.find(spaceID, on: db), let rootID = space.rootItemID,
                      let root = try await ItemRecord.find(rootID, on: db)
                else { return }
                let subtree = try await self.subtree(of: root, on: db)
                for node in subtree {
                    try await self.recordChange(node, .delete, forUser: userID, on: db)
                }
                // Links they made would otherwise keep the folder open to them.
                let mine = try await ShareLinkRecord.query(on: db)
                    .filter(\.$createdBy == userID)
                    .filter(\.$revokedAt == nil)
                    .all()
                for link in mine {
                    guard let node = subtree.first(where: { $0.id == link.itemID }) else { continue }
                    link.revokedAt = Date()
                    try await link.update(on: db)
                    try await self.recordChange(node, .upsert, on: db)
                }
            }
        }
        await self.didCommitChanges()
    }

    /// The owner deletes a shared folder: members lose it and it goes to the owner's trash.
    func unshareAndTrash(spaceID: UUID, by actor: Actor) async throws {
        try await self.exclusive {
            try await self.database.writeTransaction { db in
                guard let space = try await SpaceRecord.find(spaceID, on: db), space.$owner.id == actor.userID,
                      let rootID = space.rootItemID, let root = try await ItemRecord.find(rootID, on: db)
                else { throw AtticError.forbidden }
                let personal = try await self.personalSpace(of: actor.userID, on: db)
                let members = try await SpaceMemberRecord.query(on: db).filter(\.$space.$id == spaceID).all()
                let subtree = try await self.subtree(of: root, on: db)
                for member in members {
                    for node in subtree {
                        try await self.recordChange(node, .delete, forUser: member.$user.id, on: db)
                    }
                }
                try await SpaceMemberRecord.query(on: db).filter(\.$space.$id == spaceID).delete()
                // Fold it back into the owner's space, then trash it like any folder.
                let from = self.config.sharedPath + "/" + space.diskName
                let personalRootPath = self.spacePath(kind: .personal, diskName: personal.diskName)
                var name = space.diskName
                if let rootParent = personal.rootItemID {
                    var attempt = 2
                    while try await self.liveChild(named: name, in: rootParent, on: db) != nil
                        || DiskIO.exists(personalRootPath + "/" + name)
                    {
                        name = "\(space.diskName) \(attempt)"
                        attempt += 1
                    }
                }
                try DiskIO.rename(from, personalRootPath + "/" + name)
                let personalID = try personal.requireID()
                for node in subtree {
                    node.spaceID = personalID
                    if node.id == root.id {
                        node.parentID = personal.rootItemID
                        node.name = name
                    }
                    try await node.save(on: db)
                }
                // What was already in the folder's trash comes along, or nobody could restore it
                // and it would never be emptied.
                try await ItemRecord.query(on: db).filter(\.$spaceID == spaceID).set(\.$spaceID, to: personalID).update()
                try await VersionRecord.query(on: db)
                    .filter(\.$spaceID == spaceID)
                    .set(\.$spaceID, to: personalID)
                    .update()
                try await space.delete(on: db)
                try await self.moveToTrash(root, on: db)
            }
        }
        await self.didCommitChanges()
    }
}
