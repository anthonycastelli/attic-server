import Fluent
import SQLKit

struct CreateCoreTables: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(UserRecord.schema)
            .id()
            .field("username", .string, .required)
            .field("display_name", .string, .required)
            .field("email", .string)
            .field("password_hash", .string)
            .field("role", .string, .required)
            .field("quota_bytes", .int64)
            .field("used_bytes", .int64, .required)
            .field("can_share_public", .bool, .required)
            .field("status", .string, .required)
            .field("totp_secret", .string)
            .field("invite_code_hash", .string)
            .field("invite_expires_at", .datetime)
            .field("created_at", .datetime)
            .field("last_seen_at", .datetime)
            .unique(on: "username")
            .create()

        try await database.schema(DeviceRecord.schema)
            .id()
            .field("user_id", .uuid, .required, .references(UserRecord.schema, "id", onDelete: .cascade))
            .field("name", .string, .required)
            .field("platform", .string, .required)
            .field("refresh_token_hash", .string, .required)
            .field("client_id", .string)
            .field("scopes", .string)
            .field("created_at", .datetime)
            .field("last_seen_at", .datetime)
            .field("revoked_at", .datetime)
            .create()

        try await database.schema(SpaceRecord.schema)
            .id()
            .field("kind", .string, .required)
            .field("owner_user_id", .uuid, .required, .references(UserRecord.schema, "id"))
            .field("disk_name", .string, .required)
            .field("root_item_id", .uuid)
            .field("created_at", .datetime)
            .unique(on: "kind", "disk_name")
            .create()

        try await database.schema(SpaceMemberRecord.schema)
            .id()
            .field("space_id", .uuid, .required, .references(SpaceRecord.schema, "id", onDelete: .cascade))
            .field("user_id", .uuid, .required, .references(UserRecord.schema, "id", onDelete: .cascade))
            .field("role", .string, .required)
            .unique(on: "space_id", "user_id")
            .create()

        try await database.schema(ItemRecord.schema)
            .id()
            .field("space_id", .uuid, .required)
            .field("parent_id", .uuid)
            .field("name", .string, .required)
            .field("kind", .string, .required)
            .field("inode", .int64)
            .field("size", .int64, .required)
            .field("fs_mtime", .double, .required)
            .field("content_hash", .string)
            .field("content_version", .int64, .required)
            .field("metadata_version", .int64, .required)
            .field("mtime", .datetime, .required)
            .field("created_at", .datetime, .required)
            .field("deleted_at", .datetime)
            .field("trash_root", .bool, .required)
            .field("original_parent_id", .uuid)
            .create()

        try await database.schema(VersionRecord.schema)
            .id()
            .field("item_id", .uuid, .required)
            .field("space_id", .uuid, .required)
            .field("content_version", .int64, .required)
            .field("size", .int64, .required)
            .field("content_hash", .string)
            .field("created_at", .datetime, .required)
            .create()

        guard let sql = database as? any SQLDatabase else { return }
        // Fluent can't declare an autoincrement key that isn't its own `id`, so the change
        // log is written in SQL.
        try await sql.raw("""
        CREATE TABLE changes (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            space_id TEXT NOT NULL,
            item_id TEXT NOT NULL,
            op TEXT NOT NULL,
            user_id TEXT,
            at REAL NOT NULL
        )
        """).run()

        try await database.schema(UploadSessionRecord.schema)
            .id()
            .field("user_id", .uuid, .required)
            .field("device_name", .string)
            .field("item_id", .uuid)
            .field("parent_id", .uuid)
            .field("name", .string)
            .field("space_id", .uuid, .required)
            .field("expected_size", .int64, .required)
            .field("sha256", .string, .required)
            .field("base_content_version", .int64)
            .field("chunk_size", .int, .required)
            .field("chunk_count", .int, .required)
            .field("received", .string, .required)
            .field("received_bytes", .int64, .required)
            .field("expires_at", .datetime, .required)
            .field("created_at", .datetime)
            .create()

        try await database.schema(ShareLinkRecord.schema)
            .id()
            .field("token", .string, .required)
            .field("item_id", .uuid, .required)
            .field("created_by", .uuid, .required)
            .field("kind", .string, .required)
            .field("expires_at", .datetime)
            .field("password_hash", .string)
            .field("require_sign_in", .bool, .required)
            .field("allow_download", .bool, .required)
            .field("allow_upload", .bool, .required)
            .field("download_count", .int, .required)
            .field("revoked_at", .datetime)
            .field("created_at", .datetime)
            .unique(on: "token")
            .create()

        try await database.schema(AuditEventRecord.schema)
            .id()
            .field("at", .datetime, .required)
            .field("user_id", .uuid)
            .field("username", .string)
            .field("action", .string, .required)
            .field("detail", .string, .required)
            .field("ip", .string)
            .field("client", .string)
            .create()

        try await database.schema(MarkerRecord.schema)
            .field("key", .string, .identifier(auto: false))
            .field("value", .string, .required)
            .create()

        // Names are unique among a folder's live children. The partial index lets a
        // trashed item keep its name.
        try await sql.raw("""
        CREATE UNIQUE INDEX items_parent_name ON items (parent_id, name) WHERE deleted_at IS NULL
        """).run()
        try await sql.raw("CREATE INDEX items_space ON items (space_id)").run()
        try await sql.raw("CREATE INDEX items_inode ON items (inode)").run()
        try await sql.raw("CREATE INDEX changes_space_seq ON changes (space_id, seq)").run()
        try await sql.raw("CREATE INDEX changes_user_seq ON changes (user_id, seq)").run()
        try await sql.raw("CREATE INDEX versions_item ON versions (item_id, content_version)").run()
        try await sql.raw("CREATE INDEX share_links_item ON share_links (item_id)").run()
        try await sql.raw("CREATE INDEX audit_at ON audit_events (at)").run()
    }

    func revert(on database: any Database) async throws {
        for schema in [
            MarkerRecord.schema, AuditEventRecord.schema, ShareLinkRecord.schema, UploadSessionRecord.schema,
            "changes", VersionRecord.schema, ItemRecord.schema, SpaceMemberRecord.schema, SpaceRecord.schema,
            DeviceRecord.schema, UserRecord.schema,
        ] {
            try await database.schema(schema).delete()
        }
    }
}
