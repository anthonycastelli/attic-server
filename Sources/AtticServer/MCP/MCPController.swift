import AtticAPI
import Vapor

/// The MCP endpoint: JSON-RPC 2.0 over Streamable HTTP, answering each POST with one JSON
/// reply. Assistants sign in with OAuth and see only the tools their scopes allow.
struct MCPController: RouteCollection {
    static let protocolVersion = "2025-06-18"
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    func boot(routes: any RoutesBuilder) throws {
        routes.post("mcp", use: self.handle)
        routes.get("mcp", use: self.stream)
        routes.delete("mcp", use: self.end)
    }

    struct RPCRequest: Decodable {
        var jsonrpc: String
        var id: JSONValue?
        var method: String
        var params: JSONValue?
    }

    @Sendable
    func handle(req: Request) async throws -> Response {
        guard try await req.settings.current().mcpEnabled else { throw Abort(.notFound) }
        // Browsers can't call this: only a bearer token from OAuth is accepted, never the
        // web session cookie, and a cross-site Origin is refused.
        guard req.headers.bearerAuthorization != nil, let context = req.authContext else { throw AtticError.unauthenticated }
        if let origin = req.headers.first(name: .origin), origin != OAuthController.issuer(for: req) {
            throw Abort(.forbidden, reason: "Cross-origin requests aren't allowed.")
        }
        let body = req.body.data.map { Data(buffer: $0) } ?? Data()
        let decoder = JSONDecoder()
        if let batch = try? decoder.decode([RPCRequest].self, from: body) {
            var replies: [JSONValue] = []
            for message in batch {
                if let reply = await self.reply(to: message, context: context, req: req) { replies.append(reply) }
            }
            return try self.json(replies.isEmpty ? nil : .array(replies), req: req)
        }
        guard let message = try? decoder.decode(RPCRequest.self, from: body), message.jsonrpc == "2.0" else {
            return try self.json(Self.error(nil, code: -32700, message: "The request isn't valid JSON-RPC 2.0."), req: req)
        }
        return try await self.json(self.reply(to: message, context: context, req: req), req: req)
    }

    /// Attic sends nothing unprompted, so there's no event stream to open.
    @Sendable
    func stream(req: Request) async throws -> Response {
        Response(status: .methodNotAllowed)
    }

    @Sendable
    func end(req: Request) async throws -> Response {
        Response(status: .noContent)
    }

    private func json(_ value: JSONValue?, req: Request) throws -> Response {
        guard let value else { return Response(status: .accepted) }
        let response = Response(status: .ok)
        try response.content.encode(value, as: .json)
        return response
    }

    static func error(_ id: JSONValue?, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id ?? .null, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }

    static func result(_ id: JSONValue?, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id ?? .null, "result": result]
    }

    func tools(for context: AuthContext) -> [MCPTool] {
        MCPTools.all.filter { context.allows($0.scope) }
    }

    /// Answers one message; notifications (no id) get no answer.
    func reply(to message: RPCRequest, context: AuthContext, req: Request) async -> JSONValue? {
        let id = message.id
        switch message.method {
        case "initialize":
            let requested = message.params?["protocolVersion"]?.string ?? Self.protocolVersion
            let version = Self.supportedVersions.contains(requested) ? requested : Self.protocolVersion
            let name = (try? await req.settings.current().name) ?? "Attic"
            return Self.result(id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "attic", "title": .string(name), "version": .string(req.attic.version)],
                "instructions": "Files in the user's Attic home server. Paths start at / for the top of their Attic.",
            ])
        case "ping":
            return Self.result(id, [:])
        case "tools/list":
            return Self.result(id, ["tools": .array(self.tools(for: context).map(\.definition))])
        case "tools/call":
            guard let name = message.params?["name"]?.string else {
                return Self.error(id, code: -32602, message: "tools/call needs a tool name.")
            }
            guard let tool = MCPTools.all.first(where: { $0.name == name }) else {
                return Self.error(id, code: -32602, message: "There's no tool called \(name).")
            }
            guard context.allows(tool.scope) else {
                return Self.result(id, Self.toolResult("This assistant wasn't given permission to \(tool.scope.rawValue). Reconnect it to grant more.", isError: true))
            }
            var arguments: [String: JSONValue] = [:]
            if case let .object(object)? = message.params?["arguments"] { arguments = object }
            do {
                let text = try await tool.run(MCPCall(arguments: arguments, context: context, req: req))
                if !tool.readOnly {
                    await req.accounts.audit(user: context.user, action: "mcp_\(name)", detail: arguments["path"]?.string ?? "", client: context.deviceName)
                }
                return Self.result(id, Self.toolResult(text, isError: false))
            } catch let error as MCPToolError {
                return Self.result(id, Self.toolResult(error.message, isError: true))
            } catch let error as AtticError {
                return Self.result(id, Self.toolResult(error.reason, isError: true))
            } catch {
                req.logger.report(error: error)
                return Self.result(id, Self.toolResult("Something went wrong on the server.", isError: true))
            }
        default:
            if id == nil { return nil }
            return Self.error(id, code: -32601, message: "Attic doesn't support \(message.method).")
        }
    }

    static func toolResult(_ text: String, isError: Bool) -> JSONValue {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }
}
