import AtticAPI
import Vapor

/// `/storage`: where someone's space went, and what they could clear out.
struct StoragePageController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get("storage", use: self.page)
    }

    struct Segment: Encodable {
        var label: String
        var size: String
        var percent: Double
        var style: String
    }

    struct FileRow: Encodable {
        var id: UUID
        var name: String
        var folder: String
        var size: String
        var modified: String
        var href: String
        var folderHref: String?
        var icon: String
        var thumb: String?
    }

    struct Group: Encodable {
        var size: String
        var extra: String
        var files: [FileRow]
    }

    struct Context: Encodable {
        var title = "Storage – Attic"
        var section = "storage"
        var user: Web.ShellUser
        var summary: String
        var segments: [Segment]
        var largest: [FileRow]
        var duplicates: [Group]
        var duplicateTotal: String
        var oldVideos: [FileRow]
        var trash: String?
        var versions: String?
    }

    static func label(_ kind: StorageCategory.Kind) -> String {
        switch kind {
        case .photos: "Photos"
        case .videos: "Videos"
        case .music: "Music"
        case .documents: "Documents"
        case .archives: "Archives"
        case .other: "Other"
        }
    }

    @Sendable
    func page(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let zone = try await req.settings.current().timeZone
        let report = try await req.store.spaceReport(for: context.userID)

        // The bar: each kind, then versions and the trash, against the quota (or what's used).
        let whole = Double(max(report.quotaBytes ?? report.usedBytes, report.usedBytes, 1))
        var segments = report.categories.map {
            Segment(label: Self.label($0.kind), size: Web.size($0.bytes), percent: Double($0.bytes) / whole * 100, style: $0.kind.rawValue)
        }
        if report.versionsBytes > 0 {
            segments.append(Segment(label: "Earlier versions", size: Web.size(report.versionsBytes),
                                    percent: Double(report.versionsBytes) / whole * 100, style: "versions"))
        }
        if report.trashBytes > 0 {
            segments.append(Segment(label: "Trash", size: Web.size(report.trashBytes),
                                    percent: Double(report.trashBytes) / whole * 100, style: "trash"))
        }

        func row(_ file: StorageFile) -> FileRow {
            let item = file.item
            return FileRow(
                id: item.id,
                name: item.name,
                folder: file.folder.isEmpty ? "My Attic" : file.folder,
                size: Web.size(item.size),
                modified: Web.date(item.modifiedAt, timeZone: zone),
                href: "/item/\(item.id.uuidString)",
                folderHref: item.parentID.map { "/browse/\($0.uuidString)" },
                icon: Web.icon(item.kind, name: item.name),
                thumb: WebController.thumb(item, size: .small),
            )
        }

        var summary = "\(Web.size(report.usedBytes)) used"
        if let quota = report.quotaBytes { summary += " of \(Web.size(quota))" }
        return try await req.view.render("storage", Context(
            user: Web.shellUser(user),
            summary: summary,
            segments: segments,
            largest: report.largest.map(row),
            duplicates: report.duplicates.map {
                Group(size: Web.size($0.size), extra: Web.size($0.extraBytes), files: $0.files.map(row))
            },
            duplicateTotal: Web.size(report.duplicateBytes),
            oldVideos: report.oldVideos.map(row),
            trash: report.trashBytes > 0 ? Web.size(report.trashBytes) : nil,
            versions: report.versionsBytes > 0 ? Web.size(report.versionsBytes) : nil,
        ))
    }
}
