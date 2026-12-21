import AtticAPI
import Fluent
import FluentSQL
import Foundation

extension Store {
    // MARK: - Stars

    func setStar(_ itemID: UUID, starred: Bool, for userID: UUID) async throws -> ItemRecord {
        let (item, _) = try await self.item(itemID, for: userID)
        let existing = try await StarRecord.query(on: self.database)
            .filter(\.$userID == userID).filter(\.$itemID == itemID).first()
        if starred, existing == nil {
            try await StarRecord(userID: userID, itemID: itemID).create(on: self.database)
        } else if !starred, let existing {
            try await existing.delete(on: self.database)
        }
        return item
    }

    /// The IDs among these that the person starred.
    func starredIDs(_ ids: [UUID], for userID: UUID, on db: (any Database)? = nil) async throws -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        return try await Set(StarRecord.query(on: db ?? self.database)
            .filter(\.$userID == userID).filter(\.$itemID ~~ ids).all().map(\.itemID))
    }

    /// Starred items the person can still see, most recently starred first.
    func starred(for userID: UUID) async throws -> [ItemRecord] {
        let stars = try await StarRecord.query(on: self.database)
            .filter(\.$userID == userID).sort(\.$createdAt, .descending).all()
        let spaces = try await Set(self.accessibleSpaces(for: userID).map(\.spaceID))
        let items = try await ItemRecord.query(on: self.database).filter(\.$id ~~ stars.map(\.itemID)).all()
        let byID = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.id.map { ($0, item) } })
        return stars.compactMap { byID[$0.itemID] }.filter { !$0.isDeleted && spaces.contains($0.spaceID) }
    }

    /// Files that changed most recently anywhere the person can see.
    func recent(for userID: UUID, limit: Int = 50) async throws -> [ItemRecord] {
        let spaces = try await self.accessibleSpaces(for: userID).map(\.spaceID)
        return try await ItemRecord.query(on: self.database)
            .filter(\.$spaceID ~~ spaces)
            .filter(\.$kind == .file)
            .filter(\.$deletedAt == nil)
            .sort(\.$modifiedAt, .descending)
            .limit(limit * 2)
            .all()
            .filter { !$0.name.hasPrefix(".") }
            .prefix(limit)
            .map(\.self)
    }

    // MARK: - Comments

    func comments(on itemID: UUID, for userID: UUID) async throws -> [CommentDTO] {
        let (item, access) = try await self.item(itemID, for: userID)
        let comments = try await CommentRecord.query(on: self.database)
            .filter(\.$itemID == itemID).sort(\.$createdAt).all()
        let users = try await UserRecord.query(on: self.database).filter(\.$id ~~ comments.map(\.userID)).all()
        return try comments.map { comment in
            let author = users.first { $0.id == comment.userID }
            return try CommentDTO(
                id: comment.requireID(),
                itemID: item.requireID(),
                authorName: author?.displayName ?? "Someone",
                authorUsername: author?.username ?? "",
                body: comment.body,
                createdAt: comment.createdAt,
                canDelete: comment.userID == userID || access.isOwner,
            )
        }
    }

    func addComment(_ body: String, on itemID: UUID, by userID: UUID) async throws -> CommentRecord {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AtticError(.badRequest, "A comment can't be empty.") }
        guard text.count <= CreateCommentRequest.maxLength else {
            throw AtticError(.badRequest, "A comment can be at most \(CreateCommentRequest.maxLength) characters.")
        }
        let (item, _) = try await self.item(itemID, for: userID)
        let comment = CommentRecord()
        comment.itemID = itemID
        comment.userID = userID
        comment.body = text
        comment.createdAt = Date()
        try await comment.create(on: self.database)
        try await self.notifyComment(comment, on: item)
        return comment
    }

    func deleteComment(_ commentID: UUID, by userID: UUID) async throws {
        guard let comment = try await CommentRecord.find(commentID, on: self.database) else {
            throw AtticError.notFound("Comment")
        }
        let (_, access) = try await self.item(comment.itemID, for: userID)
        guard comment.userID == userID || access.isOwner else { throw AtticError.forbidden }
        try await comment.delete(on: self.database)
    }

    /// The `@username`s in a comment, lowercased.
    static func mentions(in text: String) -> Set<String> {
        var names: Set<String> = []
        var index = text.startIndex
        while let at = text[index...].firstIndex(of: "@") {
            let start = text.index(after: at)
            let precededByWord = at > text.startIndex && (text[text.index(before: at)].isLetter || text[text.index(before: at)].isNumber)
            let end = text[start...].firstIndex { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") } ?? text.endIndex
            var name = String(text[start ..< end])
            while name.hasSuffix(".") { name.removeLast() }
            if !precededByWord, !name.isEmpty { names.insert(name.lowercased()) }
            index = end > start ? end : start
            if index >= text.endIndex { break }
        }
        return names
    }

    // MARK: - Notifications

    /// Everyone who can see items in a space: its owner and its members.
    func people(inSpace spaceID: UUID) async throws -> Set<UUID> {
        guard let space = try await SpaceRecord.find(spaceID, on: self.database) else { return [] }
        let members = try await SpaceMemberRecord.query(on: self.database).filter(\.$space.$id == spaceID).all()
        return Set([space.$owner.id] + members.map(\.$user.id))
    }

    /// The name people see for a folder: a shared folder's root shows its shared name.
    func displayName(of item: ItemRecord) async throws -> String {
        guard item.parentID == nil else { return item.name }
        return try await SpaceRecord.find(item.spaceID, on: self.database)?.diskName ?? item.name
    }

    /// A new file arrived: tells the others in a shared folder, or a file request's owner.
    func notifyAdded(_ item: ItemRecord, by actor: Actor) async {
        do {
            guard let parentID = item.parentID, let folder = try await ItemRecord.find(parentID, on: self.database) else { return }
            let folderName = try await self.displayName(of: folder)
            if let sender = actor.fileRequest {
                if let link = try await ShareLinkRecord.find(sender.linkID, on: self.database) {
                    link.uploadCount += 1
                    try await link.update(on: self.database)
                }
                try await self.notify(
                    [actor.userID], kind: .fileRequest, actorID: nil, actorName: sender.name,
                    item: parentID, itemName: folderName, detail: item.name, fold: true,
                )
                return
            }
            var people = try await self.people(inSpace: item.spaceID)
            people.remove(actor.userID)
            guard !people.isEmpty, let user = try await UserRecord.find(actor.userID, on: self.database) else { return }
            try await self.notify(
                people, kind: .added, actorID: actor.userID, actorName: user.displayName,
                item: parentID, itemName: folderName, detail: item.name, fold: true,
            )
        } catch {
            self.logger.warning("Couldn't record a notification: \(error)")
        }
    }

    /// A comment tells those it mentions, and everyone else who commented on the item or
    /// owns the folder it's in.
    func notifyComment(_ comment: CommentRecord, on item: ItemRecord) async throws {
        guard let author = try await UserRecord.find(comment.userID, on: self.database) else { return }
        let itemID = try item.requireID()
        let people = try await self.people(inSpace: item.spaceID)
        let names = Self.mentions(in: comment.body)
        var mentioned: Set<UUID> = []
        if !names.isEmpty {
            let users = try await UserRecord.query(on: self.database).filter(\.$id ~~ Array(people)).all()
            mentioned = Set(users.filter { names.contains($0.username.lowercased()) }.compactMap(\.id))
        }
        mentioned.remove(comment.userID)
        var others = try await Set(CommentRecord.query(on: self.database).filter(\.$itemID == itemID).all().map(\.userID))
        if let owner = try await SpaceRecord.find(item.spaceID, on: self.database)?.$owner.id { others.insert(owner) }
        others.formIntersection(people)
        others.subtract(mentioned)
        others.remove(comment.userID)
        let detail = comment.body.count > 140 ? String(comment.body.prefix(139)) + "…" : comment.body
        let name = try await self.displayName(of: item)
        try await self.notify(mentioned, kind: .mention, actorID: comment.userID, actorName: author.displayName,
                              item: itemID, itemName: name, detail: detail, fold: false)
        try await self.notify(others, kind: .comment, actorID: comment.userID, actorName: author.displayName,
                              item: itemID, itemName: name, detail: detail, fold: false)
    }

    /// With `fold`, adds to an unread notification of the same kind, person and folder from
    /// the last hour instead of making another.
    func notify(
        _ userIDs: Set<UUID>, kind: NotificationDTO.Kind, actorID: UUID?, actorName: String,
        item: UUID?, itemName: String, detail: String, fold: Bool,
    ) async throws {
        let now = Date()
        for userID in userIDs {
            if fold, let item {
                let recent = try await NotificationRecord.query(on: self.database)
                    .filter(\.$userID == userID)
                    .filter(\.$kind == kind.rawValue)
                    .filter(\.$itemID == item)
                    .filter(\.$actorName == actorName)
                    .filter(\.$readAt == nil)
                    .filter(\.$createdAt > now.addingTimeInterval(-3600))
                    .first()
                if let recent {
                    recent.count += 1
                    recent.createdAt = now
                    try await recent.update(on: self.database)
                    continue
                }
            }
            let record = NotificationRecord()
            record.userID = userID
            record.kind = kind.rawValue
            record.actorID = actorID
            record.actorName = actorName
            record.itemID = item
            record.itemName = itemName
            record.detail = detail
            record.count = 1
            record.createdAt = now
            try await record.create(on: self.database)
        }
    }

    func notifications(for userID: UUID, limit: Int = 100) async throws -> NotificationsPage {
        let records = try await NotificationRecord.query(on: self.database)
            .filter(\.$userID == userID).sort(\.$createdAt, .descending).limit(limit).all()
        let unread = try await NotificationRecord.query(on: self.database)
            .filter(\.$userID == userID).filter(\.$readAt == nil).count()
        // Several notifications are often about the same folder: walk up from each once.
        var paths: [UUID: String?] = [:]
        var notifications: [NotificationDTO] = []
        for record in records {
            var dto = try record.dto()
            if let itemID = record.itemID {
                if paths[itemID] == nil { paths[itemID] = .some(try? await self.displayPath(of: itemID, for: userID)) }
                dto.itemPath = paths[itemID] ?? nil
            }
            notifications.append(dto)
        }
        return NotificationsPage(notifications: notifications, unreadCount: unread)
    }

    /// Where an item is, as this person sees it, ending with the item itself:
    /// "My Attic/Projects/Traps_01". Throws when it's gone or they can no longer see it.
    func displayPath(of itemID: UUID, for userID: UUID) async throws -> String {
        var components: [String] = []
        var next: UUID? = itemID
        while let id = next, components.count < 50 {
            let (item, _) = try await self.item(id, for: userID)
            let dto = try await self.dto(item, for: userID)
            components.insert(dto.parentID == nil ? "My Attic" : dto.name, at: 0)
            next = dto.parentID
        }
        return components.joined(separator: "/")
    }

    func markNotificationsRead(_ ids: [UUID]?, for userID: UUID) async throws {
        var query = NotificationRecord.query(on: self.database)
            .filter(\.$userID == userID).filter(\.$readAt == nil)
        if let ids { query = query.filter(\.$id ~~ ids) }
        try await query.set(\.$readAt, to: Date()).update()
    }

    /// Nightly: notifications older than 90 days go, read or not, and stars and comments
    /// of items purged from the trash.
    func pruneCollaboration() async throws {
        let db = self.backgroundDatabase
        try await self.exclusive {
            try await NotificationRecord.query(on: db)
                .filter(\.$createdAt < Date().addingTimeInterval(-90 * 86400)).delete()
            if let sql = db as? any SQLDatabase {
                try await sql.raw("DELETE FROM stars WHERE item_id NOT IN (SELECT id FROM items)").run()
                try await sql.raw("DELETE FROM comments WHERE item_id NOT IN (SELECT id FROM items)").run()
            }
        }
    }
}
