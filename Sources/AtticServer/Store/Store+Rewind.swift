import AtticAPI
import Fluent
import Foundation

extension Store {
    // MARK: - Deleted items

    /// What was deleted from a folder and is still in the trash, newest first. Empty for
    /// someone who can't write there, since they couldn't restore it.
    func deletedItems(in folderID: UUID, for userID: UUID) async throws -> [ItemRecord] {
        let (folder, access) = try await self.item(folderID, for: userID)
        guard folder.kind == .folder else { throw AtticError(.badRequest, "Only folders have deleted items.") }
        guard access.canWrite else { return [] }
        return try await ItemRecord.query(on: self.database)
            .filter(\.$spaceID == folder.spaceID)
            .filter(\.$isTrashRoot == true)
            .filter(\.$originalParentID == folderID)
            .sort(\.$deletedAt, .descending)
            .all()
    }

    // MARK: - Rewind

    /// Puts a folder back as it was at `date`: what was deleted since comes back from the
    /// trash, what was edited goes back to its version from then, and what was added goes
    /// to the trash. Nothing is lost: today's content stays as versions, and removed items
    /// stay in the trash. Renames and moves aren't undone.
    ///
    /// With `dryRun`, only works out the plan.
    func rewind(_ folderID: UUID, to date: Date, dryRun: Bool, by actor: Actor) async throws -> RewindPlan {
        let plan = try await self.rewindPlan(folderID, to: date, for: actor.userID)
        guard !dryRun else { return plan.public(applied: false) }
        // Each step takes the write lock itself, and each leaves the tree whole, so a step
        // that fails (an item changed meanwhile) skips that item and the rest go on.
        var skipped = plan.skipped
        // New things go first, so what comes back gets its own name rather than " (restored)".
        // What's new inside a deleted folder can only go once the folder is back.
        var removed: [RewindEntry] = []
        var later: [RewindEntry] = []
        for entry in plan.removed {
            do {
                try await self.trash(entry.id, by: actor)
                removed.append(entry)
            } catch { later.append(entry) }
        }
        var restored: [RewindEntry] = []
        for entry in plan.restored {
            do {
                _ = try await self.restore(entry.id, by: actor)
                restored.append(entry)
            } catch { skipped.append(entry) }
        }
        for entry in later {
            do {
                try await self.trash(entry.id, by: actor)
                removed.append(entry)
            } catch { skipped.append(entry) }
        }
        var reverted: [RewindEntry] = []
        for (entry, version) in zip(plan.reverted, plan.versions) {
            do {
                _ = try await self.restoreVersion(entry.id, version: version, by: actor)
                reverted.append(entry)
            } catch { skipped.append(entry) }
        }
        return RewindPlan(date: date, restored: restored, reverted: reverted, removed: removed, skipped: skipped, applied: true)
    }

    struct WorkingPlan {
        var restored: [RewindEntry] = []
        var reverted: [RewindEntry] = []
        /// The version to go back to, one per `reverted` entry.
        var versions: [Int64] = []
        var removed: [RewindEntry] = []
        var skipped: [RewindEntry] = []
        var date: Date

        func `public`(applied: Bool) -> RewindPlan {
            RewindPlan(date: self.date, restored: self.restored, reverted: self.reverted, removed: self.removed, skipped: self.skipped,
                       applied: applied)
        }
    }

    func rewindPlan(_ folderID: UUID, to date: Date, for userID: UUID) async throws -> WorkingPlan {
        let db = self.database
        let (folder, access) = try await self.item(folderID, for: userID)
        guard folder.kind == .folder else { throw AtticError(.badRequest, "Only folders can be rewound.") }
        guard access.canWrite else { throw AtticError.forbidden }
        guard date < Date() else { throw AtticError(.badRequest, "Choose a time in the past.") }

        var plan = WorkingPlan(date: date)
        // Every item this plan looks at, by ID, to build paths from.
        var nodes: [UUID: ItemRecord] = [:]
        var live = try await self.subtree(of: folder, on: db).filter { $0.id != folderID }
        for node in live { if let id = node.id { nodes[id] = node } }
        var inside: Set<UUID> = Set(nodes.keys).union([folderID])

        // Deleted since then: back from the trash, latest deletion first, so a folder comes
        // back before the things deleted from it earlier.
        let trashed = try await ItemRecord.query(on: db)
            .filter(\.$spaceID == folder.spaceID)
            .filter(\.$isTrashRoot == true)
            .filter(\.$deletedAt > date)
            .sort(\.$deletedAt, .descending)
            .all()
        var pending = trashed.filter { $0.createdAt <= date }
        var progressed = true
        while progressed {
            progressed = false
            for root in pending {
                guard let parent = root.originalParentID, inside.contains(parent), let rootID = root.id else { continue }
                let subtree = try await self.subtree(of: root, includeDeleted: true, on: db)
                    .filter { $0.deletedAt == root.deletedAt }
                for node in subtree { if let id = node.id { nodes[id] = node; inside.insert(id) } }
                live += subtree
                plan.restored.append(RewindEntry(id: rootID, path: self.rewindPath(root, nodes: nodes, folderID: folderID), kind: root.kind))
                pending.removeAll { $0.id == rootID }
                progressed = true
                break
            }
        }

        // Added since then: to the trash, only the topmost of each added subtree.
        let added = Set(live.filter { $0.createdAt > date }.compactMap(\.id))
        for node in live {
            guard let id = node.id, added.contains(id) else { continue }
            let parent = node.isTrashRoot ? node.originalParentID : node.parentID
            if let parent, added.contains(parent) { continue }
            plan.removed.append(RewindEntry(id: id, path: self.rewindPath(node, nodes: nodes, folderID: folderID), kind: node.kind))
        }

        // Edited since then: back to the version that was current at `date`.
        let edited = live.filter { $0.kind == .file && $0.createdAt <= date && $0.modifiedAt > date && !self.isUnder($0, added, nodes) }
        let editedIDs = edited.compactMap(\.id)
        let versions = editedIDs.isEmpty ? [] : try await VersionRecord.query(on: db)
            .filter(\.$itemID ~~ editedIDs)
            .filter(\.$createdAt <= date)
            .all()
        for file in edited {
            guard let id = file.id else { continue }
            let entry = RewindEntry(id: id, path: self.rewindPath(file, nodes: nodes, folderID: folderID), kind: .file)
            if let version = versions.filter({ $0.itemID == id }).max(by: { $0.contentVersion < $1.contentVersion }) {
                plan.reverted.append(entry)
                plan.versions.append(version.contentVersion)
            } else {
                plan.skipped.append(entry)
            }
        }

        // Deleted since then, but gone from the trash or from somewhere else: can't come back.
        for root in pending where root.originalParentID.map(inside.contains) == true {
            if let id = root.id {
                plan.skipped.append(RewindEntry(id: id, path: self.rewindPath(root, nodes: nodes, folderID: folderID), kind: root.kind))
            }
        }

        for keyPath in [\WorkingPlan.restored, \WorkingPlan.removed, \WorkingPlan.skipped] {
            plan[keyPath: keyPath].sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return plan
    }

    private func isUnder(_ node: ItemRecord, _ ids: Set<UUID>, _ nodes: [UUID: ItemRecord]) -> Bool {
        var parent = node.isTrashRoot ? node.originalParentID : node.parentID
        var depth = 0
        while let id = parent, depth < 512 {
            if ids.contains(id) { return true }
            guard let next = nodes[id] else { return false }
            parent = next.isTrashRoot ? next.originalParentID : next.parentID
            depth += 1
        }
        return false
    }

    /// `Taxes/2026/receipt.pdf`: the path inside the rewound folder, through trashed
    /// folders by where they were.
    private func rewindPath(_ node: ItemRecord, nodes: [UUID: ItemRecord], folderID: UUID) -> String {
        var components = [node.name]
        var parent = node.isTrashRoot ? node.originalParentID : node.parentID
        var depth = 0
        while let id = parent, id != folderID, let next = nodes[id], depth < 512 {
            components.append(next.name)
            parent = next.isTrashRoot ? next.originalParentID : next.parentID
            depth += 1
        }
        return components.reversed().joined(separator: "/")
    }
}
