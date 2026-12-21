import AtticAPI
import Fluent
import Foundation
import JWT
import Vapor

/// The signed-in user behind a request.
struct AuthContext: Sendable {
    var user: UserRecord
    var userID: UUID
    var deviceID: UUID
    var deviceName: String
    var platform: DevicePlatform
    var scopes: Set<Scope>

    var actor: Actor { Actor(userID: self.userID, deviceName: self.deviceName) }

    func allows(_ scope: Scope) -> Bool {
        if scope == .admin, !self.user.role.isAdmin { return false }
        return self.scopes.contains(.full) || self.scopes.contains(scope)
    }
}

extension Request {
    private struct AuthKey: StorageKey {
        typealias Value = AuthContext
    }

    var authContext: AuthContext? {
        get { self.storage[AuthKey.self] }
        set { self.storage[AuthKey.self] = newValue }
    }

    /// The signed-in user, or 401.
    func requireAuth(_ scope: Scope = .read) throws -> AuthContext {
        guard let context = self.authContext else { throw AtticError.unauthenticated }
        guard context.allows(scope) else { throw AtticError.forbidden }
        return context
    }

    func requireAdmin() throws -> AuthContext {
        let context = try self.requireAuth(.admin)
        guard context.user.role.isAdmin else { throw AtticError.forbidden }
        return context
    }
}

/// Accepts a bearer access token (the apps and MCP clients) or the web session cookie.
/// Doesn't refuse anything itself: routes call `requireAuth`.
struct AuthenticateMiddleware: AsyncMiddleware {
    /// The session cookie's name on plain HTTP. Not "attic_session": that name may still be
    /// held by a Secure cookie from the HTTPS address on the same host (cookies don't keep
    /// ports apart), and a browser won't let a plain-HTTP page replace a Secure cookie.
    static let sessionCookie = "attic_web_session"
    /// Its name on HTTPS. The prefix makes browsers insist on Secure, so the two never meet.
    static let secureSessionCookie = "__Secure-attic_session"
    /// The name from before the two were kept apart, cleared on sign-out.
    static let legacySessionCookie = "attic_session"

    static func sessionCookie(for request: Request) -> String {
        Web.isHTTPS(request) ? self.secureSessionCookie : self.sessionCookie
    }

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        if let bearer = request.headers.bearerAuthorization {
            request.authContext = try await self.context(fromAccessToken: bearer.token, request: request)
        } else if let cookie = request.cookies[Self.sessionCookie(for: request)]?.string, Self.allowsCookie(request) {
            let session = WebController.session(fromCookie: cookie)
            request.authContext = try await self.context(fromSession: session.token, request: request)
            let response = try await next.respond(to: request)
            // Start a remembered session's lifetime over on each page visit, unless the page
            // just signed in or out (and set the cookie itself).
            if session.remember, request.authContext != nil, request.method == .GET, !request.url.path.hasPrefix("/api/"),
               response.cookies[Self.sessionCookie(for: request)] == nil {
                WebController.setSession(token: session.token, remember: true, on: response, req: request)
            }
            return response
        }
        return try await next.respond(to: request)
    }

    /// The session cookie signs changes to the API only from Attic's own pages, which send
    /// `X-Attic-Web`. Another site can make a browser send the cookie, but not that header.
    static func allowsCookie(_ request: Request) -> Bool {
        if request.method == .GET || request.method == .HEAD { return true }
        let path = request.url.path
        guard path.hasPrefix("/api/") || path.hasPrefix("/mcp") else { return true }
        return request.headers.first(name: "X-Attic-Web") == "1"
    }

    private func context(fromAccessToken token: String, request: Request) async throws -> AuthContext {
        let payload: AccessPayload
        do {
            payload = try await request.jwt.verify(token, as: AccessPayload.self)
        } catch {
            throw AtticError(.notAuthenticated, "The access token is invalid or has expired.")
        }
        guard let userID = UUID(uuidString: payload.sub.value), let deviceID = UUID(uuidString: payload.did),
              let device = try await DeviceRecord.find(deviceID, on: request.db), device.revokedAt == nil,
              device.$user.id == userID,
              let user = try await UserRecord.find(userID, on: request.db)
        else { throw AtticError(.notAuthenticated, "This device was signed out.") }
        guard user.status == .active else { throw AtticError(.forbidden, "This account is turned off.") }
        try await self.touch(device, request: request)
        return AuthContext(
            user: user,
            userID: userID,
            deviceID: deviceID,
            deviceName: device.name,
            platform: device.platform,
            scopes: Scope.parse(payload.scp),
        )
    }

    /// The web pages keep a long-lived session token in an HttpOnly cookie, backed by a
    /// device record like any app, so it shows in the device list and can be revoked.
    private func context(fromSession token: String, request: Request) async throws -> AuthContext? {
        guard let device = try await DeviceRecord.query(on: request.db)
            .filter(\.$refreshTokenHash == RandomToken.hash(token))
            .filter(\.$platform == .web)
            .filter(\.$revokedAt == nil)
            .with(\.$user)
            .first(),
            device.user.status == .active
        else { return nil }
        try await self.touch(device, request: request)
        return try AuthContext(
            user: device.user,
            userID: device.user.requireID(),
            deviceID: device.requireID(),
            deviceName: device.name,
            platform: .web,
            scopes: [.full],
        )
    }

    /// Updates "last seen" at most once a minute per device. Skipped while something else
    /// writes (a scan, a nightly job): waiting for SQLite's write lock would hold this
    /// request's connection, and every request behind it would time out. The next request
    /// tries again.
    private func touch(_ device: DeviceRecord, request: Request) async throws {
        let now = Date()
        if let last = device.lastSeenAt, now.timeIntervalSince(last) < 60 { return }
        _ = try await request.store.exclusiveIfIdle {
            device.lastSeenAt = now
            try await device.update(on: request.db)
            try await UserRecord.query(on: request.db)
                .filter(\.$id == device.$user.id)
                .set(\.$lastSeenAt, to: now)
                .update()
        }
    }
}
