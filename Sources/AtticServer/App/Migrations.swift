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
    }
}
