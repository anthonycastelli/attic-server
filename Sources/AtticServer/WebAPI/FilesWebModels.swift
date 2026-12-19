import AtticAPI
import Foundation
import Vapor

/// What the web app's files pages get from `/api/v1/web/...`: the same rows and words the
/// server-rendered pages showed, so the pages look the same. Dates and sizes come formatted
/// in the server's time zone.
enum FilesWeb {
    /// One folder above an item, for the breadcrumb trail.
    struct Crumb: Encodable {
        var id: UUID?
        var name: String
    }

    /// One file or folder in a folder, a search, Starred or Recent.
    struct Row: Encodable {
        var id: UUID
        var parentID: UUID?
        var name: String
        var href: String
        /// The name of the item's icon in /icons.svg.
        var icon: String
        var thumb: String?
        /// The bigger picture for grid tiles.
        var cover: String?
        var meta: String
        var modified: String
        var size: String
        var isFile: Bool
        var isShared: Bool
        var hasLink: Bool
        var canShare: Bool
        /// Folders, but not the top one: opens Share with… for people on this server.
        var canShareWith: Bool
        var canRename: Bool
        var canDelete: Bool
        var isStarred: Bool
    }

    struct Folder: Encodable {
        var id: UUID
        var name: String
        var canWrite: Bool
        var canShareWith: Bool
        /// A file request needs a folder below the top one, and permission to make links.
        var canRequestFiles: Bool
        /// "12 items · 3.4 MB".
        var summary: String
        var items: [Row]
    }

    struct FileItem: Encodable {
        var id: UUID
        var parentID: UUID?
        var name: String
        var size: String
        var modified: String
        var canShare: Bool
        var canRename: Bool
        var canDelete: Bool
        var canWrite: Bool
        var isStarred: Bool
    }

    struct Link: Encodable {
        var id: UUID
        var url: String
        var summary: String
    }

    struct Comment: Encodable {
        var id: UUID
        var author: String
        var initials: String
        var when: String
        var body: String
        var canDelete: Bool
    }

    struct Version: Encodable {
        var number: Int64
        var date: String
        var size: String
    }

    struct File: Encodable {
        var item: FileItem
        var preview: FilePreview
        var links: [Link]
        var comments: [Comment]
        var versions: [Version]
        /// Where Close goes: the folder the file is in.
        var backHref: String
    }

    /// `/browse`, `/browse/:id` and `/item/:id`: a folder's contents, or a file's own page.
    struct ItemPage: Encodable {
        /// "folder" or "file".
        var kind: String
        var title: String
        var crumbs: [Crumb]
        var folder: Folder?
        var file: File?
    }

    /// Search, Starred and Recent: a list of items with a heading.
    struct ItemList: Encodable {
        var heading: String
        var summary: String
        var items: [Row]
        var rootID: UUID?
    }

    struct ActivityRow: Encodable {
        var id: UUID
        var text: String
        /// The folder or file it's about: "My Attic/Projects/Traps_01".
        var path: String?
        var unread: Bool
        var when: String
        var href: String?
    }

    struct LinkRow: Encodable {
        var id: UUID
        var itemID: UUID
        var itemName: String
        var url: String
        var summary: String
    }

    struct TrashRow: Encodable {
        var id: UUID
        var name: String
        var deleted: String
        var size: String
    }

    struct Trash: Encodable {
        var trashDays: Int
        var rows: [TrashRow]
    }

    /// `/deleted/:id`: what was deleted from one folder.
    struct Deleted: Encodable {
        var id: UUID
        var name: String
        var trashDays: Int
        var rows: [TrashRow]
    }

    /// `/rewind/:id`: the folder being put back.
    struct Rewind: Encodable {
        var id: UUID
        var name: String
        var crumbs: [Crumb]
        var trashDays: Int
    }

    // MARK: Storage

    struct Segment: Encodable {
        var label: String
        var size: String
        var percent: Double
        var style: String
    }

    struct StorageRow: Encodable {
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

    struct StorageGroup: Encodable {
        var size: String
        var extra: String
        var files: [StorageRow]
    }

    struct Storage: Encodable {
        var summary: String
        var segments: [Segment]
        var largest: [StorageRow]
        var duplicates: [StorageGroup]
        var duplicateTotal: String
        var oldVideos: [StorageRow]
        var trash: String?
        var versions: String?
        var trashDays: Int
    }
}

extension FilesWeb {
    static func row(_ dto: ItemDTO, timeZone: String) -> Row {
        Row(
            id: dto.id,
            parentID: dto.parentID,
            name: dto.name,
            href: "/browse/\(dto.id.uuidString)",
            icon: Web.icon(dto.kind, name: dto.name),
            thumb: self.thumb(dto, size: .small),
            cover: self.thumb(dto, size: .large),
            meta: dto.snippet.map { "…\($0)…" } ?? Web.meta(dto.kind, name: dto.name, size: dto.size),
            modified: Web.date(dto.modifiedAt, timeZone: timeZone),
            size: dto.kind == .folder ? "—" : Web.size(dto.size),
            isFile: dto.kind == .file,
            isShared: dto.isShared,
            hasLink: dto.hasActiveLink,
            canShare: dto.capabilities.canShare,
            canShareWith: self.canShareWith(dto),
            canRename: dto.capabilities.canRename && dto.parentID != nil,
            canDelete: dto.capabilities.canDelete && dto.parentID != nil,
            isStarred: dto.isStarred ?? false,
        )
    }

    /// Where a file's picture comes from: a drawn thumbnail when the server can draw one,
    /// else the file itself for the image types browsers show.
    static func thumb(_ dto: ItemDTO, size: ThumbnailSize) -> String? {
        guard dto.kind == .file else { return nil }
        if Thumbnails.canDraw(dto.name), Thumbnails.toolsInstalled {
            return "/thumb/\(dto.id.uuidString)?size=\(size.rawValue)&v=\(dto.contentVersion)"
        }
        return Web.hasThumbnail(dto.name) ? "/view/\(dto.id.uuidString)" : nil
    }

    static func canShareWith(_ dto: ItemDTO) -> Bool {
        dto.kind == .folder && dto.capabilities.canShare && dto.parentID != nil
    }

    static func storageLabel(_ kind: StorageCategory.Kind) -> String {
        switch kind {
        case .photos: "Photos"
        case .videos: "Videos"
        case .music: "Music"
        case .documents: "Documents"
        case .archives: "Archives"
        case .other: "Other"
        }
    }
}
