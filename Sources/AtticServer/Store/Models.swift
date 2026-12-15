import AtticAPI
import Fluent
import Foundation

// The core tables from the build plan. Every model is a Fluent class; enums are stored
// as their raw strings so the database stays readable with the sqlite3 shell.

final class UserRecord: Model, @unchecked Sendable {
    static let schema = "users"

    @ID(key: .id) var id: UUID?
    @Field(key: "username") var username: String
    @Field(key: "display_name") var displayName: String
    @OptionalField(key: "email") var email: String?
    /// `nil` until the invite is redeemed.
    @OptionalField(key: "password_hash") var passwordHash: String?
    @Field(key: "role") var role: UserRole
    @OptionalField(key: "quota_bytes") var quotaBytes: Int64?
    /// Recomputed in the same transaction as every commit, delete and purge.
    @Field(key: "used_bytes") var usedBytes: Int64
    @Field(key: "can_share_public") var canSharePublic: Bool
    @Field(key: "status") var status: UserStatus
    /// Sealed TOTP secret, when two-factor is on.
    @OptionalField(key: "totp_secret") var totpSecret: String?
    @OptionalField(key: "invite_code_hash") var inviteCodeHash: String?
    @OptionalField(key: "invite_expires_at") var inviteExpiresAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "last_seen_at") var lastSeenAt: Date?
    /// The short domain this person's links use: a host, `off`, or `nil` for the server's default.
    @OptionalField(key: "short_link_domain") var shortLinkDomain: String?
    /// Days this person's new public links last; 0 never expires, `nil` uses the server's default.
    @OptionalField(key: "public_link_expiry_days") var publicLinkExpiryDays: Int?

    init() {}

    init(
        id: UUID? = nil,
        username: String,
        displayName: String,
        email: String?,
        role: UserRole,
        quotaBytes: Int64?,
        canSharePublic: Bool = true,
        status: UserStatus,
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.email = email
        self.role = role
        self.quotaBytes = quotaBytes
        self.usedBytes = 0
        self.canSharePublic = canSharePublic
        self.status = status
    }
}

final class DeviceRecord: Model, @unchecked Sendable {
    static let schema = "devices"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_id") var user: UserRecord
    @Field(key: "name") var name: String
    @Field(key: "platform") var platform: DevicePlatform
    @Field(key: "refresh_token_hash") var refreshTokenHash: String
    /// The refresh token this one replaced, still accepted once in case the device never
    /// got the reply that carried the new one.
    @OptionalField(key: "previous_refresh_token_hash") var previousRefreshTokenHash: String?
    /// For MCP clients: the OAuth client and its granted scopes.
    @OptionalField(key: "client_id") var clientID: String?
    @OptionalField(key: "scopes") var scopes: String?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "last_seen_at") var lastSeenAt: Date?
    @OptionalField(key: "revoked_at") var revokedAt: Date?

    init() {}

    init(id: UUID? = nil, userID: UUID, name: String, platform: DevicePlatform, refreshTokenHash: String) {
        self.id = id
        self.$user.id = userID
        self.name = name
        self.platform = platform
        self.refreshTokenHash = refreshTokenHash
    }
}

enum SpaceKind: String, Codable, Sendable {
    case personal
    case shared
}

final class SpaceRecord: Model, @unchecked Sendable {
    static let schema = "spaces"

    @ID(key: .id) var id: UUID?
    @Field(key: "kind") var kind: SpaceKind
    @Parent(key: "owner_user_id") var owner: UserRecord
    /// The folder's name under `/data/users` or `/data/shared`.
    @Field(key: "disk_name") var diskName: String
    @OptionalField(key: "root_item_id") var rootItemID: UUID?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(id: UUID? = nil, kind: SpaceKind, ownerID: UUID, diskName: String) {
        self.id = id
        self.kind = kind
        self.$owner.id = ownerID
        self.diskName = diskName
    }
}

final class SpaceMemberRecord: Model, @unchecked Sendable {
    static let schema = "space_members"

    @ID(key: .id) var id: UUID?
    @Parent(key: "space_id") var space: SpaceRecord
    @Parent(key: "user_id") var user: UserRecord
    @Field(key: "role") var role: SpaceRole

    init() {}

    init(spaceID: UUID, userID: UUID, role: SpaceRole) {
        self.$space.id = spaceID
        self.$user.id = userID
        self.role = role
    }
}

final class ItemRecord: Model, @unchecked Sendable {
    static let schema = "items"

    /// Also written to the file's `user.attic.id` extended attribute.
    @ID(key: .id) var id: UUID?
    @Field(key: "space_id") var spaceID: UUID
    /// `nil` only for a space's root folder.
    @OptionalField(key: "parent_id") var parentID: UUID?
    @Field(key: "name") var name: String
    @Field(key: "kind") var kind: ItemKind
    @OptionalField(key: "inode") var inode: Int64?
    @Field(key: "size") var size: Int64
    /// The file system's modification time when the index last matched the disk.
    @Field(key: "fs_mtime") var fsMtime: Double
    @OptionalField(key: "content_hash") var contentHash: String?
    @Field(key: "content_version") var contentVersion: Int64
    @Field(key: "metadata_version") var metadataVersion: Int64
    @Field(key: "mtime") var modifiedAt: Date
    @Field(key: "created_at") var createdAt: Date
    @OptionalField(key: "deleted_at") var deletedAt: Date?
    /// The top of a trashed subtree: it sits at `.attic/trash/<id>` on disk.
    @Field(key: "trash_root") var isTrashRoot: Bool
    @OptionalField(key: "original_parent_id") var originalParentID: UUID?

    init() {}

    init(
        id: UUID? = nil,
        spaceID: UUID,
        parentID: UUID?,
        name: String,
        kind: ItemKind,
        size: Int64 = 0,
        fsMtime: Double = 0,
        inode: Int64? = nil,
        contentHash: String? = nil,
    ) {
        let now = Date()
        self.id = id
        self.spaceID = spaceID
        self.parentID = parentID
        self.name = name
        self.kind = kind
        self.size = size
        self.fsMtime = fsMtime
        self.inode = inode
        self.contentHash = contentHash
        self.contentVersion = 1
        self.metadataVersion = 1
        self.modifiedAt = now
        self.createdAt = now
        self.isTrashRoot = false
    }

    var isDeleted: Bool { self.deletedAt != nil }
}

final class VersionRecord: Model, @unchecked Sendable {
    static let schema = "versions"

    @ID(key: .id) var id: UUID?
    @Field(key: "item_id") var itemID: UUID
    @Field(key: "space_id") var spaceID: UUID
    @Field(key: "content_version") var contentVersion: Int64
    @Field(key: "size") var size: Int64
    @OptionalField(key: "content_hash") var contentHash: String?
    @Field(key: "created_at") var createdAt: Date

    init() {}

    init(itemID: UUID, spaceID: UUID, contentVersion: Int64, size: Int64, contentHash: String?, createdAt: Date) {
        self.itemID = itemID
        self.spaceID = spaceID
        self.contentVersion = contentVersion
        self.size = size
        self.contentHash = contentHash
        self.createdAt = createdAt
    }
}

enum ChangeOp: String, Codable, Sendable {
    case upsert
    case delete
}

/// The append-only change log. A client's sync anchor is the last `seq` it has seen.
final class ChangeRecord: Model, @unchecked Sendable {
    static let schema = "changes"

    @ID(custom: "seq", generatedBy: .database) var id: Int64?
    @Field(key: "space_id") var spaceID: UUID
    @Field(key: "item_id") var itemID: UUID
    @Field(key: "op") var op: ChangeOp
    /// Set for a change only one user should see, such as losing access to a shared folder.
    @OptionalField(key: "user_id") var userID: UUID?
    @Field(key: "at") var at: Date

    init() {}

    init(spaceID: UUID, itemID: UUID, op: ChangeOp, userID: UUID? = nil) {
        self.spaceID = spaceID
        self.itemID = itemID
        self.op = op
        self.userID = userID
        self.at = Date()
    }
}

final class UploadSessionRecord: Model, @unchecked Sendable {
    static let schema = "upload_sessions"

    @ID(key: .id) var id: UUID?
    @Field(key: "user_id") var userID: UUID
    @OptionalField(key: "device_name") var deviceName: String?
    @OptionalField(key: "item_id") var itemID: UUID?
    @OptionalField(key: "parent_id") var parentID: UUID?
    @OptionalField(key: "name") var name: String?
    @Field(key: "space_id") var spaceID: UUID
    @Field(key: "expected_size") var expectedSize: Int64
    @Field(key: "sha256") var sha256: String
    @OptionalField(key: "base_content_version") var baseContentVersion: Int64?
    @Field(key: "chunk_size") var chunkSize: Int
    @Field(key: "chunk_count") var chunkCount: Int
    /// Comma-separated chunk indexes received so far.
    @Field(key: "received") var received: String
    @Field(key: "received_bytes") var receivedBytes: Int64
    @Field(key: "expires_at") var expiresAt: Date
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    var receivedChunks: Set<Int> {
        get { Set(self.received.split(separator: ",").compactMap { Int($0) }) }
        set { self.received = newValue.sorted().map(String.init).joined(separator: ",") }
    }
}

final class ShareLinkRecord: Model, @unchecked Sendable {
    static let schema = "share_links"

    @ID(key: .id) var id: UUID?
    @Field(key: "token") var token: String
    /// Six letters and digits for the short domain: `https://atc.li/<code>`.
    @OptionalField(key: "short_code") var shortCode: String?
    @Field(key: "item_id") var itemID: UUID
    @Field(key: "created_by") var createdBy: UUID
    @Field(key: "kind") var kind: ShareLinkKind
    @OptionalField(key: "expires_at") var expiresAt: Date?
    @OptionalField(key: "password_hash") var passwordHash: String?
    @Field(key: "require_sign_in") var requireSignIn: Bool
    @Field(key: "allow_download") var allowDownload: Bool
    @Field(key: "allow_upload") var allowUpload: Bool
    @Field(key: "download_count") var downloadCount: Int
    @OptionalField(key: "max_downloads") var maxDownloads: Int?
    @Field(key: "view_count") var viewCount: Int
    @OptionalField(key: "last_viewed_at") var lastViewedAt: Date?
    @OptionalField(key: "last_viewed_country") var lastViewedCountry: String?
    @Field(key: "upload_count") var uploadCount: Int
    @OptionalField(key: "revoked_at") var revokedAt: Date?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    func isActive(at now: Date = Date()) -> Bool {
        if self.revokedAt != nil { return false }
        if let expiresAt, expiresAt <= now { return false }
        return true
    }

    /// Downloads have used up the link's limit.
    var downloadsUsedUp: Bool {
        self.maxDownloads.map { self.downloadCount >= $0 } ?? false
    }
}

/// Admin actions, sign-ins, link creation and revocation, MCP actions.
final class AuditEventRecord: Model, @unchecked Sendable {
    static let schema = "audit_events"

    @ID(key: .id) var id: UUID?
    @Field(key: "at") var at: Date
    @OptionalField(key: "user_id") var userID: UUID?
    @OptionalField(key: "username") var username: String?
    @Field(key: "action") var action: String
    @Field(key: "detail") var detail: String
    @OptionalField(key: "ip") var ip: String?
    /// The app, browser or MCP client name.
    @OptionalField(key: "client") var client: String?

    init() {}

    init(userID: UUID?, username: String?, action: String, detail: String, ip: String?, client: String?) {
        self.at = Date()
        self.userID = userID
        self.username = username
        self.action = action
        self.detail = detail
        self.ip = ip
        self.client = client
    }
}

/// Things the server keeps track of between runs, such as how far the change log has been
/// compacted.
final class MarkerRecord: Model, @unchecked Sendable {
    static let schema = "markers"

    @ID(custom: "key", generatedBy: .user) var id: String?
    @Field(key: "value") var value: String

    init() {}

    init(key: String, value: String) {
        self.id = key
        self.value = value
    }
}
