import Fluent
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
