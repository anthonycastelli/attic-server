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

/// The longest a link could last used to default to 365 days, which kept "Never" from
/// working. Servers still on that untouched default move to no limit; any other limit an
/// admin chose stays.
struct LiftDefaultLinkLimit: AsyncMigration {
    static let oldDefault = 365

    func prepare(on database: any Database) async throws {
        guard let record = try await SettingRecord.find("server", on: database) else { return }
        var settings = try JSONDecoder().decode(ServerSettings.self, from: Data(record.value.utf8))
        guard settings.maxLinkExpiryDays == Self.oldDefault else { return }
        settings.maxLinkExpiryDays = 0
        record.value = try String(decoding: JSONEncoder().encode(settings), as: UTF8.self)
        try await record.update(on: database)
    }

    func revert(on database: any Database) async throws {}
}
