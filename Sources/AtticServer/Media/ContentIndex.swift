import AtticAPI
import Fluent
import Foundation
import SQLKit
import Vapor

/// The words inside files, for search: a row per file in `content_index` saying which
/// content version was read, and its text in the `content_text` full-text table under the
/// same rowid. A file with nothing to read still gets a row, so it isn't tried again until
/// its content changes.
struct CreateContentIndex: AsyncMigration {
    func prepare(on database: any Database) async throws {
        guard let sql = database as? any SQLDatabase else { return }
        try await sql.raw("""
        CREATE TABLE content_index (
            rowid INTEGER PRIMARY KEY AUTOINCREMENT,
            item_id BLOB NOT NULL UNIQUE,
            content_version INTEGER NOT NULL,
            status TEXT NOT NULL,
            indexed_at REAL NOT NULL
        )
        """).run()
        try await sql.raw("""
        CREATE VIRTUAL TABLE content_text USING fts5(text, tokenize = 'unicode61 remove_diacritics 2')
        """).run()
    }

    func revert(on database: any Database) async throws {
        guard let sql = database as? any SQLDatabase else { return }
        try await sql.raw("DROP TABLE IF EXISTS content_text").run()
        try await sql.raw("DROP TABLE IF EXISTS content_index").run()
    }
}

/// The tools that read text out of files. The image ships them; a server without one
/// skips those files.
struct TextTools: Sendable {
    var pdftotext: String?
    var tesseract: String?
    var unzip: String?
    var vips: String?

    static let none = TextTools()

    static func find() -> TextTools {
        TextTools(
            pdftotext: PreviewTools.locate("pdftotext"),
            tesseract: PreviewTools.locate("tesseract"),
            unzip: PreviewTools.locate("unzip"),
            vips: PreviewTools.locate("vips"),
        )
    }
}

/// Reads one file's text.
enum TextExtractor {
    /// The most text kept per file.
    static let textLimit = 100_000
    static let plainLimit: Int64 = 4 << 20
    static let pdfLimit: Int64 = 256 << 20
    static let officeLimit: Int64 = 128 << 20
    static let photoLimit: Int64 = 64 << 20

    /// Text files read directly.
    static let plainExtensions: Set<String> = FileType.text.extensions.union(["rtf", "tex", "ini", "conf", "toml", "sh", "c", "h", "m", "rb", "go", "rs", "java", "kt", "ts", "tsx", "jsx", "sql", "srt", "vtt"])
    /// Zip packages of XML, and the parts of each that hold the words.
    static let packages: [String: [String]] = [
        "docx": ["word/document.xml", "word/header*.xml", "word/footer*.xml", "word/footnotes.xml"],
        "pptx": ["ppt/slides/slide*.xml", "ppt/notesSlides/notesSlide*.xml"],
        "xlsx": ["xl/sharedStrings.xml"],
        "odt": ["content.xml"], "ods": ["content.xml"], "odp": ["content.xml"],
    ]
    /// Photos read with OCR.
    static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "bmp", "gif"]

    static func canRead(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return self.plainExtensions.contains(ext) || ext == "pdf" || self.packages[ext] != nil
            || self.photoExtensions.contains(ext)
    }

    /// The file's words, or nil when it has none or can't be read.
    static func text(of path: String, name: String, size: Int64, tools: TextTools, work: String) async -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        let input = work + "/input"
        guard (try? FileManager.default.createSymbolicLink(atPath: input, withDestinationPath: path)) != nil else { return nil }
        var raw: String?
        if self.plainExtensions.contains(ext), size <= self.plainLimit {
            raw = self.readPlain(path)
            if ext == "html" || ext == "xml" || ext == "rtf" { raw = raw.map(self.stripMarkup) }
        } else if ext == "pdf", size <= self.pdfLimit, let pdftotext = tools.pdftotext {
            let output = work + "/out.txt"
            if await Subprocess.run(pdftotext, ["-q", "-l", "200", "-enc", "UTF-8", input, output], timeout: .seconds(60)) {
                raw = self.readPlain(output)
            }
        } else if let parts = self.packages[ext], size <= self.officeLimit, let unzip = tools.unzip {
            let folder = work + "/parts"
            // Info-ZIP returns 11 when a pattern matches nothing, so judge by what came out.
            _ = await Subprocess.run(unzip, ["-qq", "-o", "-C", input] + parts + ["-d", folder], timeout: .seconds(30))
            raw = self.readPackage(folder)
        } else if self.photoExtensions.contains(ext), size <= self.photoLimit, let tesseract = tools.tesseract, let vips = tools.vips {
            // Tesseract can't open HEIC, and big photos are slow: hand it a 2000-pixel PNG.
            let png = work + "/ocr.png"
            let base = work + "/ocr"
            if await Subprocess.run(vips, ["thumbnail", input, png, "2000", "--height", "2000", "--size", "down"],
                                    environment: ["VIPS_BLOCK_UNTRUSTED": "1", "VIPS_CONCURRENCY": "1", "HOME": work],
                                    timeout: .seconds(30)),
                await Subprocess.run(tesseract, [png, base, "--psm", "3", "quiet"],
                                     environment: ["OMP_THREAD_LIMIT": "1"], timeout: .seconds(60))
            {
                raw = self.readPlain(base + ".txt").map(self.keepWords)
            }
        }
        guard let raw else { return nil }
        let text = self.collapse(raw)
        return text.isEmpty ? nil : String(text.prefix(self.textLimit))
    }

    static func readPlain(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Int(self.plainLimit)), !data.isEmpty else { return nil }
        // Binary files that only look like text have NULs.
        if data.prefix(8192).contains(0) { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func readPackage(_ folder: String) -> String? {
        guard let enumerator = FileManager.default.enumerator(atPath: folder) else { return nil }
        var pieces: [String] = []
        for case let relative as String in enumerator where relative.hasSuffix(".xml") {
            if let xml = self.readPlain(folder + "/" + relative) {
                pieces.append(self.stripMarkup(xml))
            }
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
    }

    /// Drops tags, keeping a space where each was so words don't run together.
    static func stripMarkup(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count / 2)
        var inTag = false
        for character in text {
            if character == "<" {
                inTag = true
                result.append(" ")
            } else if character == ">" {
                inTag = false
            } else if !inTag {
                result.append(character)
            }
        }
        return result
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&#39;", with: "'")
    }

    /// OCR of a photo with no writing in it reads specks as stray letters: keep only lines
    /// with a real word.
    static func keepWords(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).filter { line in
            line.split(separator: " ").contains { word in word.count >= 3 && word.allSatisfy(\.isLetter) }
        }.joined(separator: "\n")
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}

/// Reads new and changed files in the background, a few at a time, so search finds the
/// words inside them. Uploads, edits over SMB and restores all just change an item's
/// content version, which is all this looks for.
actor ContentIndexer {
    private weak var app: Application?
    private let tools: TextTools
    private let workFolder: String
    private var task: Task<Void, Never>?
    private var wake: CheckedContinuation<Void, Never>?

    init(app: Application, tools: TextTools, workFolder: String) {
        self.app = app
        self.tools = tools
        self.workFolder = workFolder
    }

    func start() {
        guard self.task == nil else { return }
        self.task = Task { [weak self] in
            while !Task.isCancelled {
                let didWork = (try? await self?.indexBatch()) ?? 0
                if didWork == 0 { await self?.sleep(seconds: 60) }
            }
        }
    }

    func stop() {
        self.task?.cancel()
        self.task = nil
        self.wake?.resume()
        self.wake = nil
    }

    /// Something changed: look sooner than the next minute.
    func poke() {
        self.wake?.resume()
        self.wake = nil
    }

    private func sleep(seconds: Int) async {
        await withCheckedContinuation { continuation in
            self.wake = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                await self?.poke()
            }
        }
    }

    /// Indexes up to `limit` files that are new or changed since they were read. Returns
    /// how many it looked at.
    @discardableResult
    func indexBatch(limit: Int = 25) async throws -> Int {
        // Background work: off the requests' connection, and writes behind the store's lock.
        guard let app = self.app, !app.moveMode.isMoving else { return 0 }
        let db = app.store.backgroundDatabase
        guard let sql = db as? any SQLDatabase else { return 0 }
        let rows = try await sql.raw("""
        SELECT i.id AS id, i.name AS name, i.size AS size, i.content_version AS content_version
        FROM items i LEFT JOIN content_index c ON c.item_id = i.id
        WHERE i.kind = 'file' AND i.deleted_at IS NULL
          AND (c.item_id IS NULL OR c.content_version != i.content_version)
        LIMIT \(bind: limit)
        """).all()
        for row in rows {
            let id = try row.decode(column: "id", as: UUID.self)
            let name = try row.decode(column: "name", as: String.self)
            let size = try row.decode(column: "size", as: Int64.self)
            let version = try row.decode(column: "content_version", as: Int64.self)
            var text: String?
            if TextExtractor.canRead(name), let item = try await ItemRecord.find(id, on: db), !item.isDeleted {
                let path = try await app.store.path(of: item, on: db)
                let work = self.workFolder + "/" + UUID().uuidString
                try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
                text = await TextExtractor.text(of: path, name: name, size: size, tools: self.tools, work: work)
                try? FileManager.default.removeItem(atPath: work)
            }
            try await app.store.exclusive {
                try await Self.save(id: id, version: version, text: text, on: sql)
            }
        }
        return rows.count
    }

    static func save(id: UUID, version: Int64, text: String?, on sql: any SQLDatabase) async throws {
        let status = text == nil ? "empty" : "indexed"
        let now = Date().timeIntervalSince1970
        let existing = try await sql.raw("SELECT rowid FROM content_index WHERE item_id = \(bind: id)").first()
        let rowid: Int64
        if let existing {
            rowid = try existing.decode(column: "rowid", as: Int64.self)
            try await sql.raw("""
            UPDATE content_index SET content_version = \(bind: version), status = \(bind: status), indexed_at = \(bind: now)
            WHERE rowid = \(bind: rowid)
            """).run()
            try await sql.raw("DELETE FROM content_text WHERE rowid = \(bind: rowid)").run()
        } else {
            try await sql.raw("""
            INSERT INTO content_index (item_id, content_version, status, indexed_at)
            VALUES (\(bind: id), \(bind: version), \(bind: status), \(bind: now))
            """).run()
            guard let row = try await sql.raw("SELECT rowid FROM content_index WHERE item_id = \(bind: id)").first() else { return }
            rowid = try row.decode(column: "rowid", as: Int64.self)
        }
        if let text {
            try await sql.raw("INSERT INTO content_text (rowid, text) VALUES (\(bind: rowid), \(bind: text))").run()
        }
    }

    /// Drops the text of files deleted for good. Nightly.
    static func prune(on db: any Database) async throws {
        guard let sql = db as? any SQLDatabase else { return }
        try await sql.raw("""
        DELETE FROM content_text WHERE rowid IN (
            SELECT c.rowid FROM content_index c LEFT JOIN items i ON i.id = c.item_id WHERE i.id IS NULL
        )
        """).run()
        try await sql.raw("DELETE FROM content_index WHERE item_id NOT IN (SELECT id FROM items)").run()
    }

    /// How many files are read, and how many wait.
    static func progress(on db: any Database) async throws -> (indexed: Int, waiting: Int) {
        guard let sql = db as? any SQLDatabase else { return (0, 0) }
        let row = try await sql.raw("""
        SELECT
          (SELECT COUNT(*) FROM content_index WHERE status = 'indexed') AS indexed,
          (SELECT COUNT(*) FROM items i LEFT JOIN content_index c ON c.item_id = i.id
            WHERE i.kind = 'file' AND i.deleted_at IS NULL
              AND (c.item_id IS NULL OR c.content_version != i.content_version)) AS waiting
        """).first()
        return try (row?.decode(column: "indexed", as: Int.self) ?? 0, row?.decode(column: "waiting", as: Int.self) ?? 0)
    }
}

/// A search result that matched the words inside a file.
struct ContentMatch: Sendable {
    var itemID: UUID
    var snippet: String
}

extension Store {
    /// Files whose text holds every word of `text` (each also as a prefix), best first.
    func contentMatches(_ text: String, limit: Int) async throws -> [ContentMatch] {
        guard let sql = self.database as? any SQLDatabase else { return [] }
        let words = text.split(whereSeparator: { $0.isWhitespace })
            .map { $0.filter { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" } }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        // Each word quoted, so FTS5 reads nothing in it as syntax.
        let expression = words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"*" }.joined(separator: " ")
        let rows = try await sql.raw("""
        SELECT c.item_id AS item_id, snippet(content_text, 0, '', '', '…', 12) AS snippet
        FROM content_text JOIN content_index c ON c.rowid = content_text.rowid
        WHERE content_text MATCH \(bind: expression)
        ORDER BY rank
        LIMIT \(bind: limit)
        """).all()
        return try rows.map { row in
            try ContentMatch(itemID: row.decode(column: "item_id", as: UUID.self), snippet: row.decode(column: "snippet", as: String.self))
        }
    }
}

extension Application {
    private struct ContentIndexerKey: StorageKey {
        typealias Value = ContentIndexer
    }

    var contentIndexer: ContentIndexer {
        if let indexer = self.storage[ContentIndexerKey.self] { return indexer }
        let indexer = ContentIndexer(app: self, tools: .find(), workFolder: self.attic.uploadsPath + "/index")
        self.storage[ContentIndexerKey.self] = indexer
        return indexer
    }
}
