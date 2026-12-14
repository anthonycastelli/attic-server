import AtticAPI
import Fluent
import FluentSQL
import Foundation

/// A person's star on an item.
final class StarRecord: Model, @unchecked Sendable {
    static let schema = "stars"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "item_id") var itemID: UUID
    @Field(key: "created_at") var createdAt: Date

    init() {}

    init(userID: UUID, itemID: UUID) {
        self.userID = userID
        self.itemID = itemID
        self.createdAt = Date()
    }
}

final class CommentRecord: Model, @unchecked Sendable {
    static let schema = "comments"

    @ID(key: .id) var id: UUID?
    @Field(key: "item_id") var itemID: UUID
    @Field(key: "user_id") var userID: UUID
    @Field(key: "body") var body: String
    @Field(key: "created_at") var createdAt: Date

    init() {}
}

/// Something to tell a person about. Several uploads by the same person to the same folder
/// within an hour fold into one, with `count` going up.
final class NotificationRecord: Model, @unchecked Sendable {
    static let schema = "notifications"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @Field(key: "kind") var kind: String
    @OptionalField(key: "actor_id") var actorID: UUID?
    @Field(key: "actor_name") var actorName: String
    @OptionalField(key: "item_id") var itemID: UUID?
    @Field(key: "item_name") var itemName: String
    /// The first file's name for uploads, or the start of a comment.
    @Field(key: "detail") var detail: String
    @Field(key: "count") var count: Int
    @Field(key: "created_at") var createdAt: Date
    @OptionalField(key: "read_at") var readAt: Date?

    init() {}

    var text: String {
        let what = self.count == 1 ? "“\(self.detail)”" : "\(self.count) files"
        switch NotificationDTO.Kind(rawValue: self.kind) {
        case .added: return "\(self.actorName) added \(what) to \(self.itemName)"
        case .fileRequest: return "\(self.actorName) sent \(what) to \(self.itemName)"
        case .mention: return "\(self.actorName) mentioned you on \(self.itemName): \(self.detail)"
        case .comment: return "\(self.actorName) commented on \(self.itemName): \(self.detail)"
        default: return self.detail
        }
    }

    func dto() throws -> NotificationDTO {
        try NotificationDTO(
            id: self.requireID(),
            kind: NotificationDTO.Kind(rawValue: self.kind),
            text: self.text,
            itemID: self.itemID,
            itemName: self.itemName,
            actorName: self.actorName,
            count: self.count,
            createdAt: self.createdAt,
            readAt: self.readAt,
        )
    }
}

/// Stars, comments, notifications, and the link columns for download limits, view counts
/// and file requests.
struct CreateCollaboration: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(StarRecord.schema)
            .id()
            .field("user_id", .uuid, .required)
            .field("item_id", .uuid, .required)
            .field("created_at", .datetime, .required)
            .unique(on: "user_id", "item_id")
            .create()
        try await database.schema(CommentRecord.schema)
            .id()
            .field("item_id", .uuid, .required)
            .field("user_id", .uuid, .required)
            .field("body", .string, .required)
            .field("created_at", .datetime, .required)
            .create()
        try await database.schema(NotificationRecord.schema)
            .id()
            .field("user_id", .uuid, .required)
            .field("kind", .string, .required)
            .field("actor_id", .uuid)
            .field("actor_name", .string, .required)
            .field("item_id", .uuid)
            .field("item_name", .string, .required)
            .field("detail", .string, .required)
            .field("count", .int, .required)
            .field("created_at", .datetime, .required)
            .field("read_at", .datetime)
            .create()
        try await database.schema(ShareLinkRecord.schema).field("max_downloads", .int).update()
        try await database.schema(ShareLinkRecord.schema).field("view_count", .int, .required, .sql(.default(0))).update()
        try await database.schema(ShareLinkRecord.schema).field("last_viewed_at", .datetime).update()
        try await database.schema(ShareLinkRecord.schema).field("last_viewed_country", .string).update()
        try await database.schema(ShareLinkRecord.schema).field("upload_count", .int, .required, .sql(.default(0))).update()
        if let sql = database as? any SQLDatabase {
            try await sql.raw("CREATE INDEX comments_item ON comments (item_id, created_at)").run()
            try await sql.raw("CREATE INDEX notifications_user ON notifications (user_id, created_at)").run()
        }
    }

    func revert(on database: any Database) async throws {
        for field in ["upload_count", "last_viewed_country", "last_viewed_at", "view_count", "max_downloads"] {
            try await database.schema(ShareLinkRecord.schema).deleteField(.key(.string(field))).update()
        }
        try await database.schema(NotificationRecord.schema).delete()
        try await database.schema(CommentRecord.schema).delete()
        try await database.schema(StarRecord.schema).delete()
    }
}
