import Fluent
import SQLKit
import Vapor

/// Every schema change, in the order it was made. Migrations run automatically at start-up.
enum Migrations {
    static func register(on app: Application) {
        app.migrations.add(CreateSettings())
        app.migrations.add(CreateCoreTables())
        app.migrations.add(CreateOAuthTables())
        app.migrations.add(CreateIdentities())
        app.migrations.add(AddShortCodes())
        app.migrations.add(AddLinkExpiryPreference())
        app.migrations.add(CreatePasskeys())
        app.migrations.add(LiftDefaultLinkLimit())
        app.migrations.add(CreateContentIndex())
        app.migrations.add(CreateCollaboration())
        app.migrations.add(AddPreviousRefreshToken())
        app.migrations.add(AddLookupIndexes())
    }
}

/// Keeps the refresh token a device last used, so a lost refresh reply doesn't sign it out.
struct AddPreviousRefreshToken: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(DeviceRecord.schema)
            .field("previous_refresh_token_hash", .string)
            .update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(DeviceRecord.schema)
            .deleteField("previous_refresh_token_hash")
            .update()
    }
}

/// Indexes for what every upload, folder and listing does. Without them each name check and
/// folder listing read the whole index, and each commit summed every file to update the
/// space used, under the write lock: slower with every file synced.
struct AddLookupIndexes: AsyncMigration {
    func prepare(on database: any Database) async throws {
        guard let sql = database as? any SQLDatabase else { return }
        try await sql.raw("CREATE INDEX IF NOT EXISTS items_parent_name ON items (parent_id, name)").run()
        // Covers the space-used sum, so it reads the index instead of every row.
        try await sql.raw("CREATE INDEX IF NOT EXISTS items_space_kind_size ON items (space_id, kind, size)").run()
        try await sql.raw("CREATE INDEX IF NOT EXISTS versions_space_size ON versions (space_id, size)").run()
    }

    func revert(on database: any Database) async throws {
        guard let sql = database as? any SQLDatabase else { return }
        try await sql.raw("DROP INDEX IF EXISTS items_parent_name").run()
        try await sql.raw("DROP INDEX IF EXISTS items_space_kind_size").run()
        try await sql.raw("DROP INDEX IF EXISTS versions_space_size").run()
    }
}
