import AtticAPI
import Crypto
import Fluent
import Foundation
import Vapor

/// One tool an assistant can call: its schema, the scope it needs, and what it does.
struct MCPTool: Sendable {
    var name: String
    var description: String
    var scope: Scope
    var readOnly: Bool
    var properties: [String: JSONValue]
    var required: [String]
    var run: @Sendable (MCPCall) async throws -> String

    var definition: JSONValue {
        [
            "name": .string(self.name),
            "description": .string(self.description),
            "inputSchema": ["type": "object", "properties": .object(self.properties), "required": .array(self.required.map(JSONValue.string))],
            "annotations": ["readOnlyHint": .bool(self.readOnly), "destructiveHint": .bool(self.name == "delete")],
        ]
    }
}

/// The arguments and the signed-in person for one tool call.
struct MCPCall: Sendable {
    var arguments: [String: JSONValue]
    var context: AuthContext
    var req: Request

    func string(_ key: String) throws -> String {
        guard let value = self.arguments[key]?.string, !value.isEmpty else { throw MCPToolError("\(key) is required.") }
        return value
    }

    func optionalString(_ key: String) -> String? { self.arguments[key]?.string }

    var store: Store { self.req.store }
}

struct MCPToolError: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

/// Paths look like `/Documents/Taxes/2026.pdf`, from the top of the person's Attic.
/// Shared folders appear at the top level under their names, as in Finder.
enum MCPPaths {
    static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { $0 != "." && !$0.isEmpty }
    }

    static func root(_ call: MCPCall) async throws -> ItemRecord {
        let space = try await call.store.personalSpace(of: call.context.userID)
        guard let rootID = space.rootItemID, let root = try await ItemRecord.find(rootID, on: call.req.db) else {
            throw MCPToolError("Your Attic has no top folder yet.")
        }
        return root
    }

    static func resolve(_ path: String, _ call: MCPCall) async throws -> ItemRecord {
        let parts = self.components(path)
        guard !parts.contains("..") else { throw MCPToolError("Paths can't contain '..'.") }
        var current = try await self.root(call)
        for (index, name) in parts.enumerated() {
            let currentID = try current.requireID()
            if let child = try await call.store.liveChild(named: name, in: currentID, on: call.req.db) {
                current = child
            } else if index == 0, let shared = try await self.sharedRoot(named: name, call) {
                current = shared
            } else {
                throw MCPToolError("Nothing at \(path).")
            }
        }
        // Checks access the same way the API does.
        let (item, _) = try await call.store.item(current.requireID(), for: call.context.userID)
        return item
    }

    static func sharedRoot(named name: String, _ call: MCPCall) async throws -> ItemRecord? {
        let spaces = try await call.store.accessibleSpaces(for: call.context.userID)
        let roots = spaces.filter { $0.kind == .shared }.compactMap(\.rootItemID)
        return try await ItemRecord.query(on: call.req.db).filter(\.$id ~~ roots).all().first { $0.name == name && !$0.isDeleted }
    }

    /// The folder a new item goes into, and its name.
    static func parent(of path: String, _ call: MCPCall) async throws -> (ItemRecord, String) {
        var parts = self.components(path)
        guard let name = parts.popLast() else { throw MCPToolError("Give a path that ends in a name.") }
        let parent = try await self.resolve("/" + parts.joined(separator: "/"), call)
        guard parent.kind == .folder else { throw MCPToolError("\(parts.joined(separator: "/")) isn't a folder.") }
        return (parent, name)
    }

    static func path(of item: ItemRecord, _ call: MCPCall) async throws -> String {
        var names: [String] = []
        var current: ItemRecord? = item
        while let node = current, let parentID = node.parentID {
            names.insert(node.name, at: 0)
            current = try await ItemRecord.find(parentID, on: call.req.db)
        }
        // A shared folder's own root has no parent: it shows under its name.
        if let top = current, top.id != item.id || item.parentID == nil {
            let personal = try await self.root(call)
            if top.id != personal.id { names.insert(top.name, at: 0) }
        }
        return "/" + names.joined(separator: "/")
    }
}

enum MCPTools {
    /// Text files larger than this are summarized instead of returned.
    static let maxReadBytes = 512 * 1024
    static let maxWriteBytes = 8 * 1024 * 1024

    static func line(_ item: ItemRecord, path: String) -> String {
        let kind = item.kind == .folder ? "folder" : "file, \(Web.size(item.size))"
        return "\(path) (\(kind), modified \(ISO8601DateFormatter().string(from: item.modifiedAt)))"
    }

    static func join(_ base: String, _ name: String) -> String {
        base == "/" ? "/" + name : base + "/" + name
    }

    static let all: [MCPTool] = [
        MCPTool(
            name: "list_folder",
            description: "Lists what's in a folder of the user's Attic. Use \"/\" for the top. Shared folders appear at the top level.",
            scope: .read, readOnly: true,
            properties: ["path": ["type": "string", "description": "Folder path, such as /Documents"]],
            required: [],
            run: { call in
                let path = call.optionalString("path") ?? "/"
                let folder = try await MCPPaths.resolve(path, call)
                guard folder.kind == .folder else { throw MCPToolError("\(path) is a file.") }
                var (children, _) = try await call.store.children(of: folder.requireID(), after: nil, limit: 1000)
                if folder.parentID == nil, MCPPaths.components(path).isEmpty {
                    let spaces = try await call.store.accessibleSpaces(for: call.context.userID)
                    let roots = spaces.filter { $0.kind == .shared }.compactMap(\.rootItemID)
                    children += try await ItemRecord.query(on: call.req.db).filter(\.$id ~~ roots).all()
                }
                if children.isEmpty { return "\(path) is empty." }
                let base = "/" + MCPPaths.components(path).joined(separator: "/")
                return children.sorted { $0.name.lowercased() < $1.name.lowercased() }
                    .map { Self.line($0, path: Self.join(base, $0.name)) }
                    .joined(separator: "\n")
            },
        ),
        MCPTool(
            name: "search",
            description: "Finds files and folders by name across the user's Attic, including shared folders.",
            scope: .read, readOnly: true,
            properties: [
                "query": ["type": "string", "description": "Words in the name"],
                "type": ["type": "string", "description": "Optional: document, image, video, audio, archive, code or other"],
            ],
            required: ["query"],
            run: { call in
                var query = try SearchQuery(text: call.string("query"))
                query.type = call.optionalString("type").flatMap(FileType.init(rawValue:))
                query.limit = 50
                let results = try await call.store.search(query, for: call.context.userID)
                if results.isEmpty { return "Nothing matches." }
                var lines: [String] = []
                for item in results { try await lines.append(Self.line(item, path: MCPPaths.path(of: item, call))) }
                return lines.joined(separator: "\n")
            },
        ),
        MCPTool(
            name: "read_file",
            description: "Reads a text file. Files over 512 KB, and files that aren't text, return a description instead.",
            scope: .read, readOnly: true,
            properties: ["path": ["type": "string"]],
            required: ["path"],
            run: { call in
                let path = try call.string("path")
                let item = try await MCPPaths.resolve(path, call)
                guard item.kind == .file else { throw MCPToolError("\(path) is a folder. Use list_folder.") }
                guard item.size <= Self.maxReadBytes else {
                    return "\(path) is \(Web.size(item.size)), too large to read here. Open it in Attic instead."
                }
                let data = try await Data(contentsOf: URL(fileURLWithPath: call.store.path(of: item)))
                guard let text = String(data: data, encoding: .utf8) else {
                    return "\(path) is a \(Web.kindDescription(item.name)), not text, so it can't be shown here."
                }
                return text
            },
        ),
        MCPTool(
            name: "file_info",
            description: "Size, dates, versions, links and sharing for one file or folder.",
            scope: .read, readOnly: true,
            properties: ["path": ["type": "string"]],
            required: ["path"],
            run: { call in
                let item = try await MCPPaths.resolve(call.string("path"), call)
                let id = try item.requireID()
                let dto = try await call.store.dto(item, for: call.context.userID)
                var lines = [
                    "Name: \(item.name)",
                    "Kind: \(item.kind == .folder ? "Folder" : Web.kindDescription(item.name))",
                    "Modified: \(ISO8601DateFormatter().string(from: item.modifiedAt))",
                ]
                if item.kind == .file {
                    lines.append("Size: \(Web.size(item.size))")
                    let versions = try await call.store.versions(of: id, for: call.context.userID)
                    lines.append("Earlier versions: \(versions.count)")
                }
                lines.append("Shared folder: \(dto.isShared ? "yes" : "no")")
                lines.append("Active link: \(dto.hasActiveLink ? "yes" : "no")")
                return lines.joined(separator: "\n")
            },
        ),
        MCPTool(
            name: "create_folder",
            description: "Creates a folder, such as /Projects/Garden.",
            scope: .write, readOnly: false,
            properties: ["path": ["type": "string"]],
            required: ["path"],
            run: { call in
                let (parent, name) = try await MCPPaths.parent(of: call.string("path"), call)
                let folder = try await call.store.createFolder(name: name, in: parent.requireID(), by: call.context.actor)
                return "Created \(try await MCPPaths.path(of: folder, call))."
            },
        ),
        MCPTool(
            name: "write_file",
            description: "Writes a text file, creating it or replacing what's there. The old content stays in version history.",
            scope: .write, readOnly: false,
            properties: ["path": ["type": "string"], "content": ["type": "string"]],
            required: ["path", "content"],
            run: { call in
                let path = try call.string("path")
                let content = Data((call.arguments["content"]?.string ?? "").utf8)
                guard content.count <= Self.maxWriteBytes else { throw MCPToolError("That's more than 8 MB; write smaller files.") }
                let (parent, name) = try await MCPPaths.parent(of: path, call)
                let existing = try await call.store.liveChild(named: name, in: parent.requireID(), on: call.req.db)
                if let existing, existing.kind == .folder { throw MCPToolError("\(path) is a folder.") }
                let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
                let request = try CreateUploadRequest(
                    itemID: existing?.requireID(),
                    parentID: existing == nil ? parent.requireID() : nil,
                    name: existing == nil ? name : nil,
                    size: Int64(content.count),
                    sha256: hash,
                    baseContentVersion: existing?.contentVersion,
                )
                let session = try await call.store.createUpload(request, by: call.context.actor)
                let sessionID = try session.requireID()
                var index = 0
                var offset = 0
                repeat {
                    let end = min(offset + session.chunkSize, content.count)
                    _ = try await call.store.writeChunk(sessionID, index: index, data: ByteBuffer(data: content[offset ..< end]), for: call.context.userID)
                    index += 1
                    offset = end
                } while offset < content.count
                let item = try await call.store.commitUpload(sessionID, by: call.context.actor)
                return "\(existing == nil ? "Created" : "Updated") \(try await MCPPaths.path(of: item, call)) (\(Web.size(item.size)))."
            },
        ),
        MCPTool(
            name: "move",
            description: "Moves or renames a file or folder. The destination is the new full path.",
            scope: .write, readOnly: false,
            properties: ["from": ["type": "string"], "to": ["type": "string"]],
            required: ["from", "to"],
            run: { call in
                let item = try await MCPPaths.resolve(call.string("from"), call)
                let (parent, name) = try await MCPPaths.parent(of: call.string("to"), call)
                let moved = try await call.store.update(
                    item.requireID(),
                    name: name == item.name ? nil : name,
                    parentID: parent.id == item.parentID ? nil : parent.requireID(),
                    baseMetadataVersion: nil,
                    by: call.context.actor,
                )
                return "Moved to \(try await MCPPaths.path(of: moved, call))."
            },
        ),
        MCPTool(
            name: "delete",
            description: "Moves a file or folder to the trash. It can be restored from the trash in Attic.",
            scope: .write, readOnly: false,
            properties: ["path": ["type": "string"]],
            required: ["path"],
            run: { call in
                let path = try call.string("path")
                let item = try await MCPPaths.resolve(path, call)
                guard item.parentID != nil else { throw MCPToolError("The top folder can't be deleted.") }
                try await call.store.trash(item.requireID(), by: call.context.actor)
                return "Moved \(path) to the trash."
            },
        ),
        MCPTool(
            name: "create_link",
            description: "Creates a share link anyone can open. Optionally give a password (6+ characters) and a number of days until it expires.",
            scope: .share, readOnly: false,
            properties: [
                "path": ["type": "string"],
                "password": ["type": "string"],
                "expires_in_days": ["type": "integer"],
            ],
            required: ["path"],
            run: { call in
                let item = try await MCPPaths.resolve(call.string("path"), call)
                let password = call.optionalString("password")
                let request = CreateShareLinkRequest(
                    kind: password == nil ? .public : .private,
                    password: password,
                    expiresInDays: call.arguments["expires_in_days"]?.int,
                )
                let link = try await call.req.sharing.create(request, for: item.requireID(), by: call.context)
                let (url, homeOnly) = try await call.req.sharing.url(for: link.token)
                var text = "Link: \(url.absoluteString)"
                if let expires = link.expiresAt { text += "\nExpires: \(ISO8601DateFormatter().string(from: expires))" }
                if homeOnly { text += "\nThis link works only on the home network until remote access is set up." }
                return text
            },
        ),
        MCPTool(
            name: "storage_report",
            description: "Disk space and each person's usage on the server. Admins only.",
            scope: .admin, readOnly: true,
            properties: [:],
            required: [],
            run: { call in
                guard call.context.user.role.isAdmin else { throw MCPToolError("Only admins can see this.") }
                let report = try await call.store.storageReport()
                var lines = [
                    "Disk: \(Web.size(report.volumeTotalBytes)), \(Web.size(report.volumeFreeBytes)) free",
                    "Used by Attic: \(Web.size(report.atticUsedBytes))",
                ]
                lines += report.users.map { "\($0.username): \(Web.size($0.usedBytes))" + ($0.quotaBytes.map { " of \(Web.size($0))" } ?? "") }
                return lines.joined(separator: "\n")
            },
        ),
    ]
}
