import AtticAPI
import Fluent
import Foundation

/// Broad kinds of file, judged by extension, for search filters and web previews.
enum FileType: String, Codable, Sendable, CaseIterable {
    case image
    case video
    case audio
    case pdf
    case document
    case text
    case archive

    static func of(_ name: String) -> FileType? {
        let ext = (name as NSString).pathExtension.lowercased()
        return self.allCases.first { $0.extensions.contains(ext) }
    }

    var extensions: Set<String> {
        switch self {
        case .image: ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg", "avif"]
        case .video: ["mov", "mp4", "m4v", "avi", "mkv", "webm"]
        case .audio: ["mp3", "m4a", "aac", "wav", "aiff", "flac", "ogg"]
        case .pdf: ["pdf"]
        case .document: ["doc", "docx", "pages", "xls", "xlsx", "numbers", "ppt", "pptx", "key", "odt", "ods", "rtf"]
        case .text: ["txt", "md", "markdown", "csv", "json", "xml", "yaml", "yml", "log", "swift", "py", "js", "html", "css"]
        case .archive: ["zip", "tar", "gz", "tgz", "7z", "rar", "dmg"]
        }
    }
}

struct SearchQuery: Sendable {
    var text: String
    var kind: ItemKind?
    var type: FileType?
    var modifiedAfter: Date?
    var modifiedBefore: Date?
    var minSize: Int64?
    var maxSize: Int64?
    var limit: Int = 100

    /// Every filter but the text, for results found another way.
    func matchesFilters(_ item: ItemRecord) -> Bool {
        if let kind, item.kind != kind { return false }
        if let type, item.kind != .file || FileType.of(item.name) != type { return false }
        if let modifiedAfter, item.modifiedAt < modifiedAfter { return false }
        if let modifiedBefore, item.modifiedAt > modifiedBefore { return false }
        if let minSize, item.size < minSize { return false }
        if let maxSize, item.size > maxSize { return false }
        return true
    }
}

/// One search result: the item, and for a match inside the file, the passage around it.
struct SearchHit: Sendable {
    var item: ItemRecord
    var snippet: String?
}

extension Store {
    /// Searches names, then the words inside files, across every space the user can see.
    /// Name matches come first.
    func searchHits(_ query: SearchQuery, for userID: UUID) async throws -> [SearchHit] {
        let byName = try await self.search(query, for: userID)
        var hits = byName.map { SearchHit(item: $0, snippet: nil) }
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2, query.kind != .folder, hits.count < query.limit else { return hits }
        let matches = try await self.contentMatches(text, limit: query.limit * 3)
        guard !matches.isEmpty else { return hits }
        let seen = Set(byName.compactMap(\.id))
        let spaceIDs = Set(try await self.accessibleSpaces(for: userID).map(\.spaceID))
        let records = try await ItemRecord.query(on: self.database).filter(\.$id ~~ matches.map(\.itemID)).all()
        let byID = Dictionary(uniqueKeysWithValues: records.compactMap { record in record.id.map { ($0, record) } })
        for match in matches where hits.count < query.limit && !seen.contains(match.itemID) {
            guard let item = byID[match.itemID], !item.isDeleted, spaceIDs.contains(item.spaceID),
                  query.matchesFilters(item) else { continue }
            hits.append(SearchHit(item: item, snippet: match.snippet))
        }
        return hits
    }

    /// Searches names across every space the user can see.
    func search(_ query: SearchQuery, for userID: UUID) async throws -> [ItemRecord] {
        let spaceIDs = try await self.accessibleSpaces(for: userID).map(\.spaceID)
        var builder = ItemRecord.query(on: self.database)
            .filter(\.$spaceID ~~ spaceIDs)
            .filter(\.$deletedAt == nil)
            .filter(\.$parentID != nil)
        let text = query.text.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            builder = builder.filter(\.$name, .custom("LIKE"), "%\(Self.escapeLike(text))%")
        }
        if let kind = query.kind { builder = builder.filter(\.$kind == kind) }
        if let after = query.modifiedAfter { builder = builder.filter(\.$modifiedAt >= after) }
        if let before = query.modifiedBefore { builder = builder.filter(\.$modifiedAt <= before) }
        if let min = query.minSize { builder = builder.filter(\.$size >= min) }
        if let max = query.maxSize { builder = builder.filter(\.$size <= max) }
        // The type filter is by extension, so fetch more and filter here.
        let fetched = try await builder
            .sort(\.$modifiedAt, .descending)
            .limit(query.type == nil ? query.limit : query.limit * 10)
            .all()
        guard let type = query.type else { return fetched }
        return Array(fetched.filter { $0.kind == .file && FileType.of($0.name) == type }.prefix(query.limit))
    }

    private static func escapeLike(_ text: String) -> String {
        // SQLite's LIKE has no default escape character; drop the wildcards instead.
        text.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "_", with: "")
    }
}
