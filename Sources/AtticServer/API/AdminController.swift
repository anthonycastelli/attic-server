import AtticAPI
import Fluent
import Vapor

/// The admin API, used by the Mac app's Admin pane and the web console.
struct AdminController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let admin = routes.grouped("admin")
        admin.get("users", use: self.users)
        admin.post("users", use: self.createUser)
        admin.patch("users", ":userID", use: self.updateUser)
        admin.delete("users", ":userID", use: self.deleteUser)
        admin.post("users", ":userID", "invite", use: self.resetInvite)
        admin.post("users", ":userID", "password", use: self.setPassword)
        admin.get("storage", use: self.storage)
        admin.get("links", use: self.links)
        admin.delete("links", ":linkID", use: self.revokeLink)
        admin.get("health", use: self.health)
    }

    static func userID(_ req: Request) throws -> UUID {
        guard let id = req.parameters.get("userID", as: UUID.self) else { throw AtticError.notFound("User") }
        return id
    }

    @Sendable
    func users(req: Request) async throws -> [UserDTO] {
        _ = try req.requireAdmin()
        var result: [UserDTO] = []
        for user in try await UserRecord.query(on: req.db).sort(\.$username).all() {
            try await result.append(req.accounts.userDTO(user))
        }
        return result
    }

    @Sendable
    func createUser(req: Request) async throws -> Response {
        let context = try req.requireAdmin()
        var body = try req.content.decode(AdminCreateUserRequest.self)
        if body.role == .admin, context.user.role != .owner {
            throw AtticError(.forbidden, "Only the owner can make admins.")
        }
        if body.quotaBytes == nil {
            body.quotaBytes = try await req.settings.current().defaultQuotaBytes
        }
        let (user, code) = try await req.accounts.createUser(body)
        await req.accounts.audit(user: context.user, action: "user_created", detail: user.username, ip: req.clientIP)
        let created = try await AdminCreatedUser(
            user: req.accounts.userDTO(user),
            inviteCode: code,
            inviteURL: Self.inviteURL(req: req, code: code),
        )
        let response = Response(status: .created)
        try response.content.encode(created, as: .json)
        return response
    }

    static func inviteURL(req: Request, code: String) async throws -> URL {
        let settings = try await req.settings.current()
        let server = settings.publicBaseURL ?? URL(string: ServerSettings.homeHTTPURL(host: "attic.local", port: req.attic.httpPort))!
        return InviteLink(server: server, code: code).webURL
    }

    @Sendable
    func updateUser(req: Request) async throws -> UserDTO {
        let context = try req.requireAdmin()
        let body = try req.content.decode(AdminUpdateUserRequest.self)
        guard let user = try await UserRecord.find(Self.userID(req), on: req.db) else { throw AtticError.notFound("User") }
        if user.role == .owner, context.user.role != .owner { throw AtticError.forbidden }
        if let role = body.role, role != user.role {
            guard context.user.role == .owner, role != .owner, user.role != .owner else {
                throw AtticError(.forbidden, "Only the owner can promote or demote admins.")
            }
            user.role = role
        }
        if let name = body.displayName { user.displayName = name }
        if let email = body.email { user.email = email.isEmpty ? nil : email }
        if body.clearQuota == true {
            user.quotaBytes = nil
        } else if let quota = body.quotaBytes {
            user.quotaBytes = max(0, quota)
        }
        if let canShare = body.canSharePublic { user.canSharePublic = canShare }
        if let status = body.status, status != user.status {
            guard user.role != .owner else { throw AtticError(.forbidden, "The owner can't be turned off.") }
            user.status = status
            if status == .disabled {
                // Blocks sign-in and sync at once; files are kept.
                try await DeviceRecord.query(on: req.db)
                    .filter(\.$user.$id == user.requireID())
                    .filter(\.$revokedAt == nil)
                    .set(\.$revokedAt, to: Date())
                    .update()
            }
        }
        try await user.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "user_updated", detail: user.username, ip: req.clientIP)
        return try await req.accounts.userDTO(user)
    }

    /// Moves the user's files to an admin-only trash for 30 days and removes the account.
    @Sendable
    func deleteUser(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAdmin()
        guard let user = try await UserRecord.find(Self.userID(req), on: req.db) else { throw AtticError.notFound("User") }
        guard user.role != .owner else { throw AtticError(.forbidden, "The owner can't be deleted.") }
        guard user.id != context.userID else { throw AtticError(.forbidden, "You can't delete your own account.") }
        try await req.store.deleteUser(user)
        await req.accounts.audit(user: context.user, action: "user_deleted", detail: user.username, ip: req.clientIP)
        return .noContent
    }

    @Sendable
    func setPassword(req: Request) async throws -> UserDTO {
        let context = try req.requireAdmin()
        let body = try req.content.decode(AdminSetPasswordRequest.self)
        guard let user = try await UserRecord.find(Self.userID(req), on: req.db) else { throw AtticError.notFound("User") }
        try await req.accounts.setPassword(of: user, to: body.password, signOutDevices: body.signOutDevices,
                                           by: context.user, ip: req.clientIP)
        return try await req.accounts.userDTO(user)
    }

    struct InviteResponse: Content {
        var inviteCode: String
        var inviteURL: URL
    }

    /// A new one-time code: for a lost invite, or as a password reset.
    @Sendable
    func resetInvite(req: Request) async throws -> InviteResponse {
        let context = try req.requireAdmin()
        guard let user = try await UserRecord.find(Self.userID(req), on: req.db) else { throw AtticError.notFound("User") }
        // The code signs whoever holds it in as this person, so an admin can't get one for
        // another admin or the owner.
        guard context.user.role == .owner || !user.role.isAdmin || user.id == context.userID else { throw AtticError.forbidden }
        let code = try await req.accounts.resetInvite(user)
        await req.accounts.audit(user: context.user, action: "invite_reset", detail: user.username, ip: req.clientIP)
        return try await InviteResponse(inviteCode: code, inviteURL: Self.inviteURL(req: req, code: code))
    }

    @Sendable
    func storage(req: Request) async throws -> StorageReport {
        _ = try req.requireAdmin()
        return try await req.store.storageReport()
    }

    @Sendable
    func links(req: Request) async throws -> [ShareLinkDTO] {
        _ = try req.requireAdmin()
        let links = try await ShareLinkRecord.query(on: req.db).sort(\.$createdAt, .descending).all()
        return try await req.application.sharing.dtos(links)
    }

    @Sendable
    func revokeLink(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAdmin()
        guard let id = req.parameters.get("linkID", as: UUID.self),
              let link = try await ShareLinkRecord.find(id, on: req.db)
        else { throw AtticError.notFound("Link") }
        link.revokedAt = Date()
        try await link.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "link_revoked", detail: link.token, ip: req.clientIP)
        await req.store.didCommitChanges()
        return .noContent
    }

    @Sendable
    func health(req: Request) async throws -> HealthReport {
        _ = try req.requireAdmin()
        return try await req.application.healthReport()
    }
}
