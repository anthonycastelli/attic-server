import AtticAPI
import Fluent
import Foundation

/// Each person's own choice of how long new public links last, within the admin's limit.
enum LinkPreferences {
    /// The person's choice, or the server's default when they haven't made one.
    static func publicDays(for user: UserRecord, settings: ServerSettings) -> Int {
        user.publicLinkExpiryDays ?? settings.defaultLinkExpiryDays
    }

    /// Days within the admin's limit: "never" becomes the limit, and longer is cut to it.
    static func capped(_ days: Int, settings: ServerSettings) -> Int {
        let max = settings.maxLinkExpiryDays
        guard max > 0 else { return days }
        return days == 0 ? max : min(days, max)
    }

    static func dto(for user: UserRecord, settings: ServerSettings) -> LinkPreferencesDTO {
        LinkPreferencesDTO(
            publicLinkExpiryDays: self.capped(self.publicDays(for: user, settings: settings), settings: settings),
            maxLinkExpiryDays: settings.maxLinkExpiryDays,
        )
    }
}

/// Adds each person's link expiry choice. Existing accounts keep the server's default.
struct AddLinkExpiryPreference: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(UserRecord.schema).field("public_link_expiry_days", .int).update()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(UserRecord.schema).deleteField("public_link_expiry_days").update()
    }
}
