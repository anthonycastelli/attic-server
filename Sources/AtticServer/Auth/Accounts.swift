import AtticAPI
import Fluent
import Foundation
import JWT
import Vapor

/// Users, devices and tokens: creating the owner, inviting people, signing in and
/// refreshing.
struct Accounts {
    let app: Application

    var db: any Database { self.app.db }

    /// Invite codes are good for 14 days.
    static let inviteLifetime: TimeInterval = 14 * 86400

    // MARK: - Users

    static func normalizedUsername(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Usernames become folder names on disk: letters, digits, `.`, `-` and `_`.
    static func isValidUsername(_ name: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        return (2...32).contains(name.count) && name.unicodeScalars.allSatisfy { allowed.contains($0) }
            && !name.hasPrefix(".") && !name.hasPrefix("-")
    }

    static func checkPasswordStrength(_ password: String) throws {
        guard password.count >= 10 else {
            throw AtticError(.badRequest, "Use at least 10 characters for the password.")
        }
    }

    func hashPassword(_ password: String) async throws -> String {
        try await self.app.password.async.hash(password)
    }

    func verifyPassword(_ password: String, hash: String) async throws -> Bool {
        try await self.app.password.async.verify(password, created: hash)
    }

    /// The first account, created by the setup wizard (or the dev seed).
    func createOwner(username: String, displayName: String, email: String?, password: String) async throws -> UserRecord {
        let username = Self.normalizedUsername(username)
        guard Self.isValidUsername(username) else {
            throw AtticError(.badRequest, "Usernames use 2 to 32 lowercase letters, digits, dots, dashes or underscores.")
        }
        try Self.checkPasswordStrength(password)
        if try await UserRecord.query(on: self.db).filter(\.$role == .owner).first() != nil {
            throw AtticError(.forbidden, "This server already has an owner.")
        }
        let hash = try await self.hashPassword(password)
        return try await self.db.writeTransaction { db in
            let user = UserRecord(
                username: username,
                displayName: displayName,
                email: email,
                role: .owner,
                quotaBytes: nil,
                status: .active,
            )
            user.passwordHash = hash
            try await user.create(on: db)
            try await self.app.store.createPersonalSpace(for: user, on: db)
            return user
        }
    }

    /// An admin creates a user; they get a one-time invite code to set their password in
    /// the app.
    func createUser(_ request: AdminCreateUserRequest) async throws -> (UserRecord, String) {
        let username = Self.normalizedUsername(request.username)
        guard Self.isValidUsername(username) else {
            throw AtticError(.badRequest, "Usernames use 2 to 32 lowercase letters, digits, dots, dashes or underscores.")
        }
        guard request.role != .owner else { throw AtticError(.forbidden, "There is exactly one owner.") }
        if try await UserRecord.query(on: self.db).filter(\.$username == username).first() != nil {
            throw AtticError(.nameTaken, "The username “\(username)” is taken.")
        }
        let code = RandomToken.inviteCode()
        let user = try await self.db.writeTransaction { db in
            let user = UserRecord(
                username: username,
                displayName: request.displayName.isEmpty ? username : request.displayName,
                email: request.email,
                role: request.role,
                quotaBytes: request.quotaBytes,
                canSharePublic: request.canSharePublic,
                status: .invited,
            )
            user.inviteCodeHash = RandomToken.hash(code)
            user.inviteExpiresAt = Date().addingTimeInterval(Self.inviteLifetime)
            try await user.create(on: db)
            try await self.app.store.createPersonalSpace(for: user, on: db)
            return user
        }
        return (user, code)
    }

    /// A new invite code for a user who lost theirs, or a password reset by an admin.
    /// An admin sets someone else's password, for when they've forgotten it. Clears any
    /// unused invite (an invited person becomes active) and, by default, signs out every
    /// device so only the new password works.
    func setPassword(of user: UserRecord, to password: String, signOutDevices: Bool, by admin: UserRecord, ip: String?) async throws {
        guard user.id != admin.id else {
            throw AtticError(.forbidden, "Change your own password from Account.")
        }
        if user.role == .owner, admin.role != .owner {
            throw AtticError(.forbidden, "Only the owner can change the owner's password.")
        }
        if user.role == .admin, admin.role != .owner {
            throw AtticError(.forbidden, "Only the owner can change an admin's password.")
        }
        try Self.checkPasswordStrength(password)
        user.passwordHash = try await self.hashPassword(password)
        user.inviteCodeHash = nil
        user.inviteExpiresAt = nil
        if user.status == .invited { user.status = .active }
        try await user.update(on: self.db)
        if signOutDevices {
            try await DeviceRecord.query(on: self.db)
                .filter(\.$user.$id == user.requireID())
                .filter(\.$revokedAt == nil)
                .set(\.$revokedAt, to: Date())
                .update()
        }
        await self.audit(user: admin, action: "password_set_by_admin",
                         detail: user.username + (signOutDevices ? " (devices signed out)" : ""), ip: ip)
    }

    func resetInvite(_ user: UserRecord) async throws -> String {
        let code = RandomToken.inviteCode()
        user.inviteCodeHash = RandomToken.hash(code)
        user.inviteExpiresAt = Date().addingTimeInterval(Self.inviteLifetime)
        try await user.update(on: self.db)
        return code
    }

    func userDTO(_ user: UserRecord) async throws -> UserDTO {
        let id = try user.requireID()
        let root = try? await self.app.store.personalSpace(of: id).rootItemID
        let available = await self.app.store.availableBytes(for: user)
        return UserDTO(
            id: id,
            username: user.username,
            displayName: user.displayName,
            email: user.email,
            role: user.role,
            quotaBytes: user.quotaBytes,
            usedBytes: user.usedBytes,
            canSharePublic: user.canSharePublic,
            status: user.status,
            rootItemID: root,
            lastSeenAt: user.lastSeenAt,
            availableBytes: available,
        )
    }

    // MARK: - Sign-in

    func login(_ request: LoginRequest, ip: String) async throws -> TokenResponse {
        let username = Self.normalizedUsername(request.username)
        let limiter = self.app.signInLimiter
        try await limiter.check("user:" + username)
        try await limiter.check("ip:" + ip)
        guard let user = try await UserRecord.query(on: self.db).filter(\.$username == username).first(),
              let hash = user.passwordHash,
              try await self.verifyPassword(request.password, hash: hash)
        else {
            await limiter.recordFailure("user:" + username)
            await limiter.recordFailure("ip:" + ip)
            throw AtticError(.notAuthenticated, "The username or password is wrong.")
        }
        guard user.status == .active else {
            throw AtticError(.forbidden, "This account is turned off. Ask the person who runs your Attic.")
        }
        try await self.checkTwoFactor(user, code: request.totpCode, limiterKey: "user:" + username)
        await limiter.reset("user:" + username)
        await self.audit(user: user, action: "sign_in", detail: "\(request.platform.rawValue): \(request.deviceName)", ip: ip)
        return try await self.issueTokens(for: user, deviceName: request.deviceName, platform: request.platform)
    }

    /// The person an unexpired invite or sign-in code belongs to, for the web Join page.
    func invitedUser(code: String) async throws -> UserRecord? {
        let hash = RandomToken.hash(RandomToken.normalizedInvite(code))
        guard let user = try await UserRecord.query(on: self.db).filter(\.$inviteCodeHash == hash).first(),
              let expires = user.inviteExpiresAt, expires > Date()
        else { return nil }
        return user
    }

    func redeemInvite(_ request: RedeemInviteRequest, ip: String) async throws -> TokenResponse {
        let limiter = self.app.signInLimiter
        try await limiter.check("ip:" + ip)
        let hash = RandomToken.hash(RandomToken.normalizedInvite(request.code))
        guard let user = try await UserRecord.query(on: self.db).filter(\.$inviteCodeHash == hash).first(),
              let expires = user.inviteExpiresAt, expires > Date()
        else {
            await limiter.recordFailure("ip:" + ip)
            throw AtticError(.notAuthenticated, "That invite code isn't valid. Ask for a new one.")
        }
        guard user.status != .disabled else { throw AtticError(.forbidden, "This account is turned off.") }
        try Self.checkPasswordStrength(request.password)
        user.passwordHash = try await self.hashPassword(request.password)
        user.inviteCodeHash = nil
        user.inviteExpiresAt = nil
        user.status = .active
        try await user.update(on: self.db)
        await self.audit(user: user, action: "invite_redeemed", detail: request.deviceName, ip: ip)
        return try await self.issueTokens(for: user, deviceName: request.deviceName, platform: request.platform)
    }

    /// Registers the device and returns a fresh access and refresh token.
    func issueTokens(
        for user: UserRecord,
        deviceName: String,
        platform: DevicePlatform,
        scopes: Set<Scope> = [.full],
        clientID: String? = nil,
    ) async throws -> TokenResponse {
        let refresh = RandomToken.make()
        let device = try DeviceRecord(
            userID: user.requireID(),
            name: String(deviceName.prefix(80)),
            platform: platform,
            refreshTokenHash: RandomToken.hash(refresh),
        )
        device.clientID = clientID
        device.scopes = Scope.format(scopes)
        device.lastSeenAt = Date()
        try await device.create(on: self.db)
        user.lastSeenAt = Date()
        try await user.update(on: self.db)
        return try await self.tokenResponse(user: user, device: device, refresh: refresh)
    }

    /// Swaps a refresh token for a new pair. The token it replaces stays good until the
    /// device uses the new one: a reply lost to sleep or a dropped connection would
    /// otherwise leave the device holding a dead token, signed out for good. A stolen
    /// token is still only good until its owner next refreshes.
    func refresh(_ token: String) async throws -> TokenResponse {
        let hash = RandomToken.hash(token)
        guard let device = try await DeviceRecord.query(on: self.db)
            .group(.or, { $0.filter(\.$refreshTokenHash == hash).filter(\.$previousRefreshTokenHash == hash) })
            .filter(\.$revokedAt == nil)
            .with(\.$user)
            .first()
        else { throw AtticError.unauthenticated }
        let user = device.user
        guard user.status == .active else { throw AtticError(.forbidden, "This account is turned off.") }
        let refresh = RandomToken.make()
        // The current token proves the device got the last reply, so the one before it
        // retires. The previous token means that reply was lost: it stays, and the token
        // the device never received is replaced.
        if device.refreshTokenHash == hash { device.previousRefreshTokenHash = hash }
        device.refreshTokenHash = RandomToken.hash(refresh)
        device.lastSeenAt = Date()
        try await device.update(on: self.db)
        user.lastSeenAt = Date()
        try await user.update(on: self.db)
        return try await self.tokenResponse(user: user, device: device, refresh: refresh)
    }

    private func tokenResponse(user: UserRecord, device: DeviceRecord, refresh: String) async throws -> TokenResponse {
        let access = try await self.accessToken(user: user, device: device)
        return try await TokenResponse(
            accessToken: access,
            expiresIn: Int(AccessPayload.lifetime),
            refreshToken: refresh,
            deviceID: device.requireID(),
            user: self.userDTO(user),
        )
    }

    func accessToken(user: UserRecord, device: DeviceRecord) async throws -> String {
        let payload = try AccessPayload(
            sub: .init(value: user.requireID().uuidString),
            did: device.requireID().uuidString,
            scp: device.scopes ?? Scope.full.rawValue,
            exp: .init(value: Date().addingTimeInterval(AccessPayload.lifetime)),
            iat: .init(value: Date()),
        )
        return try await self.app.jwt.keys.sign(payload)
    }

    // MARK: - Audit

    func audit(user: UserRecord?, action: String, detail: String, ip: String? = nil, client: String? = nil) async {
        let event = AuditEventRecord(
            userID: user?.id,
            username: user?.username,
            action: action,
            detail: detail,
            ip: ip,
            client: client,
        )
        do {
            try await event.create(on: self.db)
        } catch {
            self.app.logger.error("Could not write the audit log: \(error)")
        }
    }
}

extension Application {
    var accounts: Accounts { Accounts(app: self) }
}

extension Request {
    var accounts: Accounts { self.application.accounts }
}
