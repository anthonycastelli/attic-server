import AtticAPI
@testable import AtticServer
import Crypto
import Foundation
import NIOCore
import Testing
import VaporTesting

/// Signs in as a user and calls the API the way the apps do.
struct TestClient {
    let app: Application
    let tokens: TokenResponse

    var root: UUID { self.tokens.user.rootItemID! }

    var headers: HTTPHeaders {
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: self.tokens.accessToken)
        return headers
    }

    static func owner(_ app: Application, username: String = "anthony") async throws -> TestClient {
        _ = try await app.accounts.createOwner(
            username: username,
            displayName: "Anthony",
            email: nil,
            password: "correct horse battery",
        )
        return try await self.login(app, username: username, password: "correct horse battery")
    }

    /// An admin invites a member, who redeems the code in the app.
    static func member(_ app: Application, username: String, quota: Int64? = nil) async throws -> TestClient {
        let (_, code) = try await app.accounts.createUser(AdminCreateUserRequest(
            username: username,
            displayName: username.capitalized,
            quotaBytes: quota,
        ))
        let tokens = try await app.accounts.redeemInvite(
            RedeemInviteRequest(code: code, password: "another good password", deviceName: "\(username)'s Mac", platform: .macOS),
            ip: "test",
        )
        return TestClient(app: app, tokens: tokens)
    }

    static func login(_ app: Application, username: String, password: String) async throws -> TestClient {
        let tokens = try await app.accounts.login(
            LoginRequest(username: username, password: password, deviceName: "Test Mac", platform: .macOS),
            ip: "test",
        )
        return TestClient(app: app, tokens: tokens)
    }

    @discardableResult
    func send<Body: Encodable & Sendable, Result: Decodable>(
        _ method: HTTPMethod,
        _ path: String,
        body: Body? = Optional<String>.none,
        as _: Result.Type = Result.self,
        expect status: HTTPStatus? = nil,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws -> Result {
        var result: Result?
        try await self.app.testing().test(method, path, headers: self.headers, beforeRequest: { req in
            if let body { try req.content.encode(body, using: AtticJSON.makeEncoder()) }
        }, afterResponse: { res in
            if let status {
                #expect(res.status == status, "\(res.body.string)", sourceLocation: sourceLocation)
            } else {
                #expect(res.status.code < 300, "\(res.body.string)", sourceLocation: sourceLocation)
            }
            result = try AtticJSON.makeDecoder().decode(Result.self, from: Data(res.body.readableBytesView))
        })
        return result!
    }

    func status(_ method: HTTPMethod, _ path: String, body: (any Encodable & Sendable)? = nil) async throws -> HTTPStatus {
        var status: HTTPStatus = .internalServerError
        try await self.app.testing().test(method, path, headers: self.headers, beforeRequest: { req in
            if let body { try req.content.encode(AnyEncodable(body), using: AtticJSON.makeEncoder()) }
        }, afterResponse: { res in
            status = res.status
        })
        return status
    }

    func error(_ method: HTTPMethod, _ path: String, body: (any Encodable & Sendable)? = nil) async throws -> APIErrorBody {
        var error: APIErrorBody?
        try await self.app.testing().test(method, path, headers: self.headers, beforeRequest: { req in
            if let body { try req.content.encode(AnyEncodable(body), using: AtticJSON.makeEncoder()) }
        }, afterResponse: { res in
            error = try AtticJSON.makeDecoder().decode(APIErrorBody.self, from: Data(res.body.readableBytesView))
        })
        return error!
    }

    func folder(_ name: String, in parent: UUID? = nil) async throws -> ItemDTO {
        try await self.send(.POST, Endpoint.items, body: CreateFolderRequest(parentID: parent ?? self.root, name: name))
    }

    func children(_ id: UUID? = nil) async throws -> [ItemDTO] {
        try await self.send(.GET, Endpoint.children(id ?? self.root), as: ChildrenPage.self).items
    }

    /// Uploads a whole file through a session, chunk by chunk.
    @discardableResult
    func upload(_ data: Data, name: String? = nil, in parent: UUID? = nil, replacing item: ItemDTO? = nil, base: Int64? = nil)
        async throws -> ItemDTO
    {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let request = CreateUploadRequest(
            itemID: item?.id,
            parentID: item == nil ? (parent ?? self.root) : nil,
            name: item == nil ? name : nil,
            size: Int64(data.count),
            sha256: hash,
            baseContentVersion: base ?? item?.contentVersion,
        )
        let session: UploadSessionDTO = try await self.send(.POST, Endpoint.uploads, body: request)
        for index in 0..<session.chunkCount where !data.isEmpty {
            let start = index * session.chunkSize
            let chunk = data[start..<min(data.count, start + session.chunkSize)]
            try await self.app.testing().test(.PUT, Endpoint.uploadChunk(session.id, index), headers: self.headers, beforeRequest: { req in
                req.body = ByteBuffer(bytes: chunk)
            }, afterResponse: { res in
                #expect(res.status == .ok, "\(res.body.string)")
            })
        }
        return try await self.send(.POST, Endpoint.commitUpload(session.id), as: ItemDTO.self)
    }

    func download(_ id: UUID) async throws -> Data {
        var data = Data()
        try await self.app.testing().test(.GET, Endpoint.content(id), headers: self.headers) { res in
            #expect(res.status == .ok)
            data = Data(res.body.readableBytesView)
        }
        return data
    }

    func changes(since: Int64) async throws -> ChangesResponse {
        try await self.send(.GET, Endpoint.changes + "?since=\(since)")
    }

    func anchor() async throws -> Int64 {
        try await self.send(.GET, Endpoint.changes, as: ChangesResponse.self).anchor
    }
}

struct AnyEncodable: Encodable, Sendable {
    let value: any Encodable & Sendable

    init(_ value: any Encodable & Sendable) {
        self.value = value
    }

    func encode(to encoder: any Encoder) throws {
        try self.value.encode(to: encoder)
    }
}
