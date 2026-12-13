import AtticAPI
import Fluent
import Foundation
import Vapor
import WebAuthn

/// A passkey: a key pair kept by the person's password manager or security key, whose
/// public half lives here. Signing in with one needs no password and no authenticator
/// code: the passkey is something they have, unlocked by Face ID, Touch ID or a PIN.
final class PasskeyRecord: Model, @unchecked Sendable {
    static let schema = "passkeys"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_id") var user: UserRecord
    /// The credential ID, base64url, as browsers report it.
    @Field(key: "credential_id") var credentialID: String
    /// The COSE public key from registration.
    @Field(key: "public_key") var publicKey: Data
    @Field(key: "sign_count") var signCount: Int
    /// Where it was added, such as "Safari on Mac".
    @Field(key: "name") var name: String
    /// The host it belongs to. A passkey only works at the address it was added on.
    @Field(key: "rp_id") var relyingPartyID: String
    /// Synced between devices, as iCloud Keychain and Google Password Manager do.
    @Field(key: "backed_up") var backedUp: Bool
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "last_used_at") var lastUsedAt: Date?

    init() {}

    init(userID: UUID, credentialID: String, publicKey: Data, signCount: Int, name: String, relyingPartyID: String, backedUp: Bool) {
        self.$user.id = userID
        self.credentialID = credentialID
        self.publicKey = publicKey
        self.signCount = signCount
        self.name = name
        self.relyingPartyID = relyingPartyID
        self.backedUp = backedUp
    }
}

struct CreatePasskeys: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(PasskeyRecord.schema)
            .id()
            .field("user_id", .uuid, .required, .references(UserRecord.schema, "id", onDelete: .cascade))
            .field("credential_id", .string, .required)
            .field("public_key", .data, .required)
            .field("sign_count", .int, .required)
            .field("name", .string, .required)
            .field("rp_id", .string, .required)
            .field("backed_up", .bool, .required)
            .field("created_at", .datetime)
            .field("last_used_at", .datetime)
            .unique(on: "credential_id")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(PasskeyRecord.schema).delete()
    }
}

// MARK: - The relying party

/// The address a passkey ceremony runs on, taken from the request. Browsers only offer
/// passkeys on https (or localhost) and on a name rather than an IP address.
struct PasskeyRelyingParty: Sendable, Equatable {
    /// The host, without scheme or port.
    var id: String
    /// Scheme, host and port, as the browser reports it in the signed client data.
    var origin: String

    init?(_ req: Request) {
        guard let header = req.headers.first(name: .host)?.lowercased(), !header.isEmpty,
              let host = URLComponents(string: "http://" + header)?.host, !host.isEmpty
        else { return nil }
        let https = Web.isHTTPS(req)
        let isLocalhost = host == "localhost" || host.hasSuffix(".localhost")
        guard https || isLocalhost, !Self.isIPAddress(host) else { return nil }
        self.id = host
        self.origin = (https ? "https://" : "http://") + header
    }

    static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    func manager(serverName: String) -> WebAuthnManager {
        WebAuthnManager(configuration: .init(relyingPartyID: self.id, relyingPartyName: serverName, relyingPartyOrigin: self.origin))
    }
}

enum Base64URL {
    static func encode(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Challenges

/// Each passkey ceremony's challenge, single use and short-lived. Kept in memory: a restart
/// only means trying again.
actor PasskeyChallenges {
    enum Purpose: Sendable, Equatable {
        case register(userID: UUID)
        case signIn
    }

    struct Entry: Sendable {
        var challenge: [UInt8]
        var purpose: Purpose
        var relyingParty: PasskeyRelyingParty
        var expires: Date
    }

    static let lifetime: TimeInterval = 300
    /// Anyone can ask for a sign-in challenge, so the table can't grow without end.
    static let capacity = 5000

    private var entries: [String: Entry] = [:]

    func store(_ challenge: [UInt8], purpose: Purpose, relyingParty: PasskeyRelyingParty) -> String {
        let now = Date()
        self.entries = self.entries.filter { $0.value.expires > now }
        if self.entries.count >= Self.capacity, let oldest = self.entries.min(by: { $0.value.expires < $1.value.expires }) {
            self.entries[oldest.key] = nil
        }
        let ticket = RandomToken.make()
        self.entries[ticket] = Entry(challenge: challenge, purpose: purpose, relyingParty: relyingParty,
                                     expires: now.addingTimeInterval(Self.lifetime))
        return ticket
    }

    func take(_ ticket: String) -> Entry? {
        guard let entry = self.entries.removeValue(forKey: ticket), entry.expires > Date() else { return nil }
        return entry
    }
}

extension Application {
    private struct PasskeyChallengesKey: StorageKey {
        typealias Value = PasskeyChallenges
    }

    var passkeyChallenges: PasskeyChallenges {
        if let challenges = self.storage[PasskeyChallengesKey.self] { return challenges }
        let challenges = PasskeyChallenges()
        self.storage[PasskeyChallengesKey.self] = challenges
        return challenges
    }
}

// MARK: - Accounts

extension Accounts {
    static let passkeyExpired = "That passkey request has expired. Try again."

    func passkeys(of userID: UUID) async throws -> [PasskeyRecord] {
        try await PasskeyRecord.query(on: self.db)
            .filter(\.$user.$id == userID)
            .sort(\.$createdAt)
            .all()
    }

    /// Options for `navigator.credentials.create()`, plus the user's existing passkeys so the
    /// browser doesn't add a second one to the same password manager.
    func beginPasskeyRegistration(for user: UserRecord, relyingParty: PasskeyRelyingParty, serverName: String) async throws
        -> (ticket: String, options: PublicKeyCredentialCreationOptions, exclude: [String])
    {
        let userID = try user.requireID()
        let options = relyingParty.manager(serverName: serverName).beginRegistration(
            user: .init(id: Array(userID.uuidString.utf8), name: user.username, displayName: user.displayName),
            attestation: .none,
            publicKeyCredentialParameters: [.init(alg: .algES256), .init(alg: .algRS256)],
            authenticatorSelection: .init(residentKey: .required, userVerification: .required),
        )
        let ticket = await self.app.passkeyChallenges.store(options.challenge, purpose: .register(userID: userID),
                                                            relyingParty: relyingParty)
        let exclude = try await self.passkeys(of: userID)
            .filter { $0.relyingPartyID == relyingParty.id }
            .map(\.credentialID)
        return (ticket, options, exclude)
    }

    /// Checks the new passkey and keeps its public key.
    @discardableResult
    func finishPasskeyRegistration(
        ticket: String,
        credential: RegistrationCredential,
        user: UserRecord,
        relyingParty: PasskeyRelyingParty,
        name: String,
        serverName: String,
        ip: String?,
    ) async throws -> PasskeyRecord {
        let userID = try user.requireID()
        guard let entry = await self.app.passkeyChallenges.take(ticket),
              entry.purpose == .register(userID: userID), entry.relyingParty == relyingParty
        else { throw AtticError(.badRequest, Self.passkeyExpired) }
        let credentialID = Base64URL.encode(credential.rawID)
        let verified: Credential
        do {
            verified = try await relyingParty.manager(serverName: serverName).finishRegistration(
                challenge: entry.challenge,
                credentialCreationData: credential,
                requireUserVerification: true,
                supportedPublicKeyAlgorithms: [.init(alg: .algES256), .init(alg: .algRS256)],
                confirmCredentialIDNotRegisteredYet: { _ in
                    try await PasskeyRecord.query(on: self.db).filter(\.$credentialID == credentialID).first() == nil
                },
            )
        } catch let error as WebAuthnError where error == .credentialIDAlreadyExists {
            throw AtticError(.nameTaken, "That passkey is already added.")
        } catch {
            self.app.logger.notice("Passkey registration failed: \(error)")
            throw AtticError(.badRequest, "That passkey couldn't be added. Try again.")
        }
        let record = PasskeyRecord(
            userID: userID,
            credentialID: credentialID,
            publicKey: Data(verified.publicKey),
            signCount: Int(verified.signCount),
            name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            relyingPartyID: relyingParty.id,
            backedUp: verified.isBackedUp,
        )
        try await record.create(on: self.db)
        await self.audit(user: user, action: "passkey_added", detail: "\(record.name) (\(relyingParty.id))", ip: ip)
        return record
    }

    /// Options for `navigator.credentials.get()`. No list of credentials: the browser offers
    /// whichever passkeys it has for this address, so no username is needed first.
    func beginPasskeySignIn(relyingParty: PasskeyRelyingParty, serverName: String) async -> (ticket: String, options: PublicKeyCredentialRequestOptions) {
        let options = relyingParty.manager(serverName: serverName).beginAuthentication(userVerification: .required)
        let ticket = await self.app.passkeyChallenges.store(options.challenge, purpose: .signIn, relyingParty: relyingParty)
        return (ticket, options)
    }

    /// Checks a passkey assertion and returns whose it is. The passkey stands in for the
    /// password and the authenticator code both.
    func verifyPasskeySignIn(
        ticket: String,
        credential: AuthenticationCredential,
        relyingParty: PasskeyRelyingParty,
        serverName: String,
        ip: String,
    ) async throws -> (UserRecord, PasskeyRecord) {
        let limiter = self.app.signInLimiter
        try await limiter.check("ip:" + ip)
        guard let entry = await self.app.passkeyChallenges.take(ticket),
              entry.purpose == .signIn, entry.relyingParty == relyingParty
        else { throw AtticError(.notAuthenticated, Self.passkeyExpired) }
        let credentialID = Base64URL.encode(credential.rawID)
        guard let record = try await PasskeyRecord.query(on: self.db)
            .filter(\.$credentialID == credentialID)
            .with(\.$user)
            .first()
        else {
            await limiter.recordFailure("ip:" + ip)
            throw AtticError(.notAuthenticated, "That passkey isn't on this server any more. Sign in with your password.")
        }
        let verified: VerifiedAuthentication
        do {
            verified = try relyingParty.manager(serverName: serverName).finishAuthentication(
                credential: credential,
                expectedChallenge: entry.challenge,
                credentialPublicKey: Array(record.publicKey),
                credentialCurrentSignCount: UInt32(clamping: record.signCount),
                requireUserVerification: true,
            )
        } catch {
            await limiter.recordFailure("ip:" + ip)
            self.app.logger.notice("Passkey sign-in failed: \(error)")
            throw AtticError(.notAuthenticated, "That passkey didn't check out. Try again.")
        }
        let user = record.user
        guard user.status == .active else {
            throw AtticError(.forbidden, "This account is turned off. Ask the person who runs your Attic.")
        }
        record.signCount = Int(verified.newSignCount)
        record.backedUp = verified.credentialBackedUp
        record.lastUsedAt = Date()
        try await record.update(on: self.db)
        return (user, record)
    }

    /// A new device and tokens after a passkey sign-in. No authenticator code: the passkey
    /// already proved both who it is and that they have the device.
    func signIn(passkey record: PasskeyRecord, user: UserRecord, deviceName: String, platform: DevicePlatform, ip: String) async throws -> TokenResponse {
        guard user.status == .active else {
            throw AtticError(.forbidden, "This account is turned off. Ask the person who runs your Attic.")
        }
        await self.app.signInLimiter.reset("user:" + user.username)
        await self.audit(user: user, action: "sign_in_passkey", detail: "\(platform.rawValue): \(deviceName) · \(record.name)", ip: ip)
        return try await self.issueTokens(for: user, deviceName: deviceName, platform: platform)
    }

    func removePasskey(_ id: UUID, from user: UserRecord, ip: String?) async throws {
        let userID = try user.requireID()
        guard let record = try await PasskeyRecord.find(id, on: self.db), record.$user.id == userID else {
            throw AtticError.notFound("Passkey")
        }
        let others = try await PasskeyRecord.query(on: self.db).filter(\.$user.$id == userID).count() - 1
        let identities = try await IdentityRecord.query(on: self.db).filter(\.$user.$id == userID).count()
        guard user.passwordHash != nil || others + identities > 0 else {
            throw AtticError(.forbidden, "Set a password before removing your only way to sign in.")
        }
        try await record.delete(on: self.db)
        await self.audit(user: user, action: "passkey_removed", detail: "\(record.name) (\(record.relyingPartyID))", ip: ip)
    }
}
