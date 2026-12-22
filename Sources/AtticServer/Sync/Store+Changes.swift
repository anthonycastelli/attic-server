import AtticAPI
import Fluent
import Foundation

extension Store {
    static let compactionMarker = "changes.compacted_through"
    static let compactionAge: TimeInterval = 90 * 86400

    /// Everything after `since` that the user can see, judged by each item's current state:
    /// an item that's live and visible now is sent whole, anything else as a deleted ID.
    func changes(since: Int64, for userID: UUID, limit: Int = 500) async throws -> ChangesResponse {
        let db = self.database
        let compactedThrough = try await self.compactedThrough(on: db)
        // Read before the rows: a change that lands between the two is then sent next time,
        // rather than skipped for good.
        let latest = try await self.latestSeq(on: db)
        // An anchor from the future is from before a backup was restored.
        if since < compactedThrough || since > latest {
            throw AtticError(.anchorExpired, "The sync anchor is too old; enumerate everything again.")
        }
        let spaces = try await self.accessibleSpaces(for: userID, on: db)
        let spaceIDs = spaces.map(\.spaceID)
        let rows = try await ChangeRecord.query(on: db)
            .filter(\.$id > since)
            .group(.or) { group in
                group.filter(\.$spaceID ~~ spaceIDs).filter(\.$userID == userID)
            }
            .sort(\.$id)
            .limit(limit * 4)
            .all()

        // Keep the last row per item, up to `limit` distinct items.
        var order: [UUID] = []
        var seen: Set<UUID> = []
        var anchor = since
        for row in rows {
            if !seen.contains(row.itemID) {
                guard order.count < limit else { break }
                seen.insert(row.itemID)
                order.append(row.itemID)
            }
            anchor = row.id ?? anchor
        }
        let hasMore = rows.count == limit * 4 || (rows.last.map { ($0.id ?? 0) > anchor } ?? false)
        if rows.isEmpty {
            anchor = latest
        }

        let records = try await ItemRecord.query(on: db).filter(\.$id ~~ order).all()
        let byID = Dictionary(uniqueKeysWithValues: records.compactMap { record in record.id.map { ($0, record) } })
        var live: [ItemRecord] = []
        var deleted: [UUID] = []
        for id in order {
            if let record = byID[id], !record.isDeleted, spaceIDs.contains(record.spaceID) {
                live.append(record)
            } else {
                deleted.append(id)
            }
        }
        let items = try await self.dtos(live, for: userID, on: db)
        return ChangesResponse(items: items, deletedIDs: deleted, anchor: anchor, hasMore: hasMore)
    }

    func compactedThrough(on db: any Database) async throws -> Int64 {
        guard let marker = try await MarkerRecord.find(Self.compactionMarker, on: db) else { return 0 }
        return Int64(marker.value) ?? 0
    }

    /// Drops change rows older than 90 days. A client whose anchor is older than that gets
    /// 410 and re-enumerates everything.
    func compactChanges(olderThan age: TimeInterval = Store.compactionAge) async throws {
        let cutoff = Date().addingTimeInterval(-age)
        try await self.exclusive { try await self.backgroundDatabase.writeTransaction { db in
            guard let newest = try await ChangeRecord.query(on: db).filter(\.$at < cutoff).max(\.$id) else { return }
            try await ChangeRecord.query(on: db).filter(\.$id <= newest).delete()
            if let marker = try await MarkerRecord.find(Self.compactionMarker, on: db) {
                marker.value = String(newest)
                try await marker.update(on: db)
            } else {
                try await MarkerRecord(key: Self.compactionMarker, value: String(newest)).create(on: db)
            }
        } }
    }
}
