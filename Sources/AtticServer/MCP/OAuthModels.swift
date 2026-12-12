import Fluent
import Foundation

/// An MCP client that registered itself (RFC 7591 dynamic registration).
final class OAuthClientRecord: Model, @unchecked Sendable {
    static let schema = "oauth_clients"

    @ID(key: .id) var id: UUID?
    @Field(key: "client_id") var clientID: String
    @Field(key: "name") var name: String
    /// Newline-separated, matched exactly.
    @Field(key: "redirect_uris") var redirectURIs: String
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?

    init() {}

    init(clientID: String, name: String, redirectURIs: [String]) {
        self.clientID = clientID
        self.name = name
        self.redirectURIs = redirectURIs.joined(separator: "\n")
    }

    var redirectURIList: [String] { self.redirectURIs.split(separator: "\n").map(String.init) }
}

/// A one-time authorization code, kept hashed, good for ten minutes.
final class OAuthCodeRecord: Model, @unchecked Sendable {
    static let schema = "oauth_codes"

    @ID(key: .id) var id: UUID?
    @Field(key: "code_hash") var codeHash: String
    @Field(key: "client_id") var clientID: String
    @Field(key: "user_id") var userID: UUID
    @Field(key: "redirect_uri") var redirectURI: String
    @Field(key: "code_challenge") var codeChallenge: String
    @Field(key: "scopes") var scopes: String
    @Field(key: "expires_at") var expiresAt: Date

    init() {}
}

struct CreateOAuthTables: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(OAuthClientRecord.schema)
            .id()
            .field("client_id", .string, .required)
            .field("name", .string, .required)
            .field("redirect_uris", .string, .required)
            .field("created_at", .datetime)
            .unique(on: "client_id")
            .create()
        try await database.schema(OAuthCodeRecord.schema)
            .id()
            .field("code_hash", .string, .required)
            .field("client_id", .string, .required)
            .field("user_id", .uuid, .required)
            .field("redirect_uri", .string, .required)
            .field("code_challenge", .string, .required)
            .field("scopes", .string, .required)
            .field("expires_at", .datetime, .required)
            .unique(on: "code_hash")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(OAuthCodeRecord.schema).delete()
        try await database.schema(OAuthClientRecord.schema).delete()
    }
}
