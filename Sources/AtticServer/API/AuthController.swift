import AtticAPI
import Fluent
import Vapor

struct AuthController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let auth = routes.grouped("auth")
        auth.post("login", use: self.login)
        auth.post("refresh", use: self.refresh)
        auth.post("logout", use: self.logout)
        auth.post("redeem-invite", use: self.redeemInvite)

        let me = routes.grouped("me")
        me.get(use: self.me)
        me.get("devices", use: self.devices)
        me.delete("devices", ":deviceID", use: self.revokeDevice)
        me.post("password", use: self.changePassword)
        me.get("link-preferences", use: self.linkPreferences)
        me.put("link-preferences", use: self.updateLinkPreferences)
    }

    @Sendable
    func login(req: Request) async throws -> TokenResponse {
        try await req.accounts.login(req.content.decode(LoginRequest.self), ip: req.clientIP)
    }

    @Sendable
    func refresh(req: Request) async throws -> TokenResponse {
        try await req.accounts.refresh(req.content.decode(RefreshRequest.self).refreshToken)
    }

    @Sendable
    func redeemInvite(req: Request) async throws -> TokenResponse {
        try await req.accounts.redeemInvite(req.content.decode(RedeemInviteRequest.self), ip: req.clientIP)
    }

    /// Signs this device out: its refresh token stops working at once.
    @Sendable
    func logout(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth()
        try await DeviceRecord.query(on: req.db)
            .filter(\.$id == context.deviceID)
            .set(\.$revokedAt, to: Date())
            .update()
        return .noContent
    }

    @Sendable
    func me(req: Request) async throws -> UserDTO {
        let context = try req.requireAuth()
        return try await req.accounts.userDTO(context.user)
    }

    @Sendable
    func devices(req: Request) async throws -> [DeviceDTO] {
        let context = try req.requireAuth()
        return try await DeviceRecord.query(on: req.db)
            .filter(\.$user.$id == context.userID)
            .filter(\.$revokedAt == nil)
            .sort(\.$lastSeenAt, .descending)
            .all()
            .map { device in
                try DeviceDTO(
                    id: device.requireID(),
                    name: device.name,
                    platform: device.platform,
                    createdAt: device.createdAt ?? Date(),
                    lastSeenAt: device.lastSeenAt,
                    isCurrent: device.id == context.deviceID,
                )
            }
    }

    // Changing the account itself takes a full sign-in: an assistant connected with some of
    // the account's access (MCP) can't sign other devices out or change how they sign in.

    @Sendable
    func revokeDevice(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.full)
        guard let id = req.parameters.get("deviceID", as: UUID.self),
              let device = try await DeviceRecord.find(id, on: req.db), device.$user.id == context.userID
        else { throw AtticError.notFound("Device") }
        device.revokedAt = Date()
        try await device.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "device_revoked", detail: device.name, ip: req.clientIP)
        return .noContent
    }

    @Sendable
    func changePassword(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.full)
        let body = try req.content.decode(ChangePasswordRequest.self)
        guard let hash = context.user.passwordHash,
              try await req.accounts.verifyPassword(body.currentPassword, hash: hash)
        else { throw AtticError(.notAuthenticated, "The current password is wrong.") }
        try Accounts.checkPasswordStrength(body.newPassword)
        context.user.passwordHash = try await req.accounts.hashPassword(body.newPassword)
        try await context.user.update(on: req.db)
        // Every other device signs in again.
        try await DeviceRecord.query(on: req.db)
            .filter(\.$user.$id == context.userID)
            .filter(\.$id != context.deviceID)
            .filter(\.$revokedAt == nil)
            .set(\.$revokedAt, to: Date())
            .update()
        await req.accounts.audit(user: context.user, action: "password_changed", detail: "", ip: req.clientIP)
        return .noContent
    }

    @Sendable
    func linkPreferences(req: Request) async throws -> LinkPreferencesDTO {
        let context = try req.requireAuth()
        return try await LinkPreferences.dto(for: context.user, settings: req.settings.current())
    }

    /// Sets how long this person's new public links last. Links already made keep their dates.
    @Sendable
    func updateLinkPreferences(req: Request) async throws -> LinkPreferencesDTO {
        let context = try req.requireAuth(.full)
        let body = try req.content.decode(UpdateLinkPreferencesRequest.self)
        guard LinkPreferencesDTO.choices.contains(body.publicLinkExpiryDays) else {
            throw AtticError(.badRequest, "Choose 30, 60 or 90 days, or never.")
        }
        let settings = try await req.settings.current()
        context.user.publicLinkExpiryDays = body.publicLinkExpiryDays
        try await context.user.update(on: req.db)
        let detail = body.publicLinkExpiryDays == 0 ? "never" : "\(body.publicLinkExpiryDays) days"
        await req.accounts.audit(user: context.user, action: "link_expiry_changed", detail: detail, ip: req.clientIP)
        return LinkPreferences.dto(for: context.user, settings: settings)
    }
}
