import AtticAPI
import Crypto
import Fluent
import Foundation
import Vapor

/// A Google or Apple account connected to an Attic account. Only someone already signed in
/// can connect one, so a provider account never creates or claims an Attic account by itself.
final class IdentityRecord: Model, @unchecked Sendable {
    static let schema = "identities"

    @ID(key: .id) var id: UUID?
    @Parent(key: "user_id") var user: UserRecord
    @Field(key: "provider") var provider: SignInProvider
    /// The provider's stable account ID (`sub`).
    @Field(key: "subject") var subject: String
    @OptionalField(key: "email") var email: String?
    @Timestamp(key: "created_at", on: .create) var createdAt: Date?
    @OptionalField(key: "last_used_at") var lastUsedAt: Date?

    init() {}

    init(userID: UUID, provider: SignInProvider, subject: String, email: String?) {
        self.$user.id = userID
        self.provider = provider
        self.subject = subject
        self.email = email
    }

    func dto() throws -> IdentityDTO {
        try IdentityDTO(id: self.requireID(), provider: self.provider, email: self.email,
                        createdAt: self.createdAt ?? Date(), lastUsedAt: self.lastUsedAt)
    }
}

struct CreateIdentities: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(IdentityRecord.schema)
            .id()
            .field("user_id", .uuid, .required, .references(UserRecord.schema, "id", onDelete: .cascade))
            .field("provider", .string, .required)
            .field("subject", .string, .required)
            .field("email", .string)
            .field("created_at", .datetime)
            .field("last_used_at", .datetime)
            .unique(on: "provider", "subject")
            .create()
    }

    func revert(on database: any Database) async throws {
        try await database.schema(IdentityRecord.schema).delete()
    }
}

/// A provider account whose token checked out.
struct VerifiedIdentity: Sendable, Equatable {
    var provider: SignInProvider
    var subject: String
    var email: String?
    /// The nonce inside the token, to compare with the one the sign-in started with.
    var nonce: String?
}

// MARK: - Settings

extension ServerSettings {
    /// Which providers work where. Sign in with Apple in the apps needs nothing set up:
    /// the system sheet issues a token for the app's own bundle ID. Google, and Apple on
    /// the web, need the owner's client IDs and a public https address to come back to.
    struct SignInAvailability {
        var appleInApps: Bool
        var appleOnWeb: Bool
        var google: Bool
        var baseURL: URL?

        var apiProviders: [SignInProvider] {
            (self.appleInApps ? [.apple] : []) + (self.google ? [.google] : [])
        }
    }

    var signInAvailability: SignInAvailability {
        let settings = self.signIn ?? SignInSettings()
        let base = self.signInBaseURL
        return SignInAvailability(
            appleInApps: settings.appleInApps,
            appleOnWeb: base != nil && !(settings.appleServicesID ?? "").isEmpty,
            google: base != nil && !(settings.googleClientID ?? "").isEmpty && settings.sealedGoogleClientSecret != nil,
            baseURL: base,
        )
    }

    /// Google and Apple only send people back to a public https address.
    var signInBaseURL: URL? {
        guard let url = self.remoteBaseURL ?? self.lanBaseURL, url.scheme == "https",
              let host = url.host(), !host.hasSuffix(".local"), host.contains(".")
        else { return nil }
        return url
    }
}

enum SignInConfig {
    /// Bundle IDs whose Sign in with Apple tokens the API accepts.
    static func appleAppIDs() -> [String] {
        let configured = Environment.get("ATTIC_APPLE_APP_IDS")?
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return configured?.isEmpty == false ? configured! : ["com.anthony.Attic"]
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// PKCE S256: base64url(SHA-256(verifier)).
    static func codeChallenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Verifying tokens

/// Checks provider tokens. Tests swap in a fake; the real one fetches Apple's and Google's
/// signing keys and talks to Google's token endpoint.
struct IdentityVerifier: Sendable {
    /// Verifies an Apple identity token for any of `audiences`.
    var apple: @Sendable (_ token: String, _ audiences: [String], _ req: Request) async throws -> VerifiedIdentity
    /// Trades a Google authorization code for an ID token and verifies it.
    var google: @Sendable (_ code: String, _ verifier: String, _ redirectURI: String, _ clientID: String,
                           _ clientSecret: String, _ req: Request) async throws -> VerifiedIdentity

    static let live = IdentityVerifier(
        apple: { token, audiences, req in
            do {
                let claims = try await req.jwt.apple.verify(token, expectedAudiences: audiences)
                return VerifiedIdentity(provider: .apple, subject: claims.subject.value, email: claims.email, nonce: claims.nonce)
            } catch {
                throw AtticError(.notAuthenticated, "Apple didn't confirm that sign-in. Try again.")
            }
        },
        google: { code, verifier, redirectURI, clientID, clientSecret, req in
            struct TokenAnswer: Content {
                var id_token: String?
            }
            let response = try await req.client.post("https://oauth2.googleapis.com/token") { request in
                try request.content.encode([
                    "code": code,
                    "client_id": clientID,
                    "client_secret": clientSecret,
                    "redirect_uri": redirectURI,
                    "grant_type": "authorization_code",
                    "code_verifier": verifier,
                ], as: .urlEncodedForm)
            }
            guard response.status == .ok, let idToken = try? response.content.decode(TokenAnswer.self).id_token else {
                req.logger.warning("Google token exchange failed: \(response.status)")
                throw AtticError(.notAuthenticated, "Google didn't confirm that sign-in. Check the Google client ID and secret in Server › Sign-in.")
            }
            do {
                let claims = try await req.jwt.google.verify(idToken, applicationIdentifier: clientID)
                let verified = claims.emailVerified?.value ?? false
                return VerifiedIdentity(provider: .google, subject: claims.subject.value,
                                        email: verified ? claims.email : nil, nonce: claims.nonce)
            } catch {
                throw AtticError(.notAuthenticated, "Google didn't confirm that sign-in. Try again.")
            }
        },
    )
}

extension Application {
    private struct VerifierKey: StorageKey {
        typealias Value = IdentityVerifier
    }

    var identityVerifier: IdentityVerifier {
        get { self.storage[VerifierKey.self] ?? .live }
        set { self.storage[VerifierKey.self] = newValue }
    }

    private struct TicketsKey: StorageKey {
        typealias Value = SignInTickets
    }

    var signInTickets: SignInTickets {
        if let tickets = self.storage[TicketsKey.self] { return tickets }
        let tickets = SignInTickets()
        self.storage[TicketsKey.self] = tickets
        return tickets
    }
}

// MARK: - One-time state for browser sign-ins

/// Short-lived, single-use state for sign-ins that go through a browser. Kept in memory:
/// a restart only means starting that sign-in again.
actor SignInTickets {
    enum Intent: Sendable, Equatable {
        /// Sign in to the web pages, then go to `next`.
        case web(next: String)
        /// Sign in to an app, which gets a one-time code back on `attic://auth`.
        case app(codeChallenge: String)
        /// Connect the provider account to `userID`, from the web pages or an app.
        case linkWeb(userID: UUID)
        case linkApp(userID: UUID)
    }

    struct Authorization: Sendable {
        var provider: SignInProvider
        var intent: Intent
        var nonce: String
        var codeVerifier: String
        /// Ties the callback to the browser that started it (a cookie), for web intents.
        var browserBinding: String?
        var expires: Date
    }

    /// Handed to an app after a browser sign-in; traded for tokens with the PKCE verifier.
    struct AppCode: Sendable {
        /// Who signed in: a connected Google or Apple account, or a passkey.
        enum Subject: Sendable, Equatable {
            case identity(UUID)
            case passkey(UUID)
        }

        var subject: Subject
        var codeChallenge: String
        var attempts = 0
        var expires: Date
    }

    /// A two-factor sign-in that just finished. Safari can fill the code and submit the
    /// form itself, so the same form can arrive twice: the second gets the same session
    /// rather than an expired sign-in.
    struct FinishedTwoFactor: Sendable {
        var refreshToken: String
        var next: String
        var remember: Bool
        var expires: Date
    }

    /// How long a repeated code submission still gets the finished session.
    static let finishedGrace: TimeInterval = 60

    /// A web sign-in waiting for its two-factor code.
    /// A sign-in that passed its first step and waits for the authenticator code.
    struct PendingTwoFactor: Sendable {
        enum Who: Sendable {
            /// Signed in with Google or Apple.
            case identity(UUID)
            /// The password was right.
            case password(userID: UUID)
        }

        var who: Who
        var next: String
        /// Remember me: the session cookie outlives the browser.
        var remember: Bool
        var attempts = 0
        var expires: Date
    }

    private var authorizations: [String: Authorization] = [:]
    private var finished: [String: FinishedTwoFactor] = [:]
    private var appCodes: [String: AppCode] = [:]
    private var pending: [String: PendingTwoFactor] = [:]
    /// From `POST /me/identities/google/start`: lets an app's browser sheet link Google.
    private var linkStarts: [String: (userID: UUID, expires: Date)] = [:]

    static let authorizationLifetime: TimeInterval = 600
    static let codeLifetime: TimeInterval = 300
    static let maxAttempts = 5

    private func sweep() {
        let now = Date()
        self.authorizations = self.authorizations.filter { $0.value.expires > now }
        self.appCodes = self.appCodes.filter { $0.value.expires > now }
        self.pending = self.pending.filter { $0.value.expires > now }
        self.finished = self.finished.filter { $0.value.expires > now }
        self.linkStarts = self.linkStarts.filter { $0.value.expires > now }
    }

    func start(_ authorization: Authorization) -> String {
        self.sweep()
        let state = RandomToken.make()
        self.authorizations[state] = authorization
        return state
    }

    func finish(state: String) -> Authorization? {
        self.sweep()
        return self.authorizations.removeValue(forKey: state)
    }

    func issueAppCode(identityID: UUID, codeChallenge: String) -> String {
        self.issueAppCode(.identity(identityID), codeChallenge: codeChallenge)
    }

    func issueAppCode(_ subject: AppCode.Subject, codeChallenge: String) -> String {
        self.sweep()
        let code = RandomToken.make()
        self.appCodes[code] = AppCode(subject: subject, codeChallenge: codeChallenge,
                                      expires: Date().addingTimeInterval(Self.codeLifetime))
        return code
    }

    /// Checks an app code and its verifier. The code stays usable until `consumeAppCode`,
    /// so a two-factor prompt can send it again, up to five tries.
    func appCode(_ code: String, verifier: String) -> AppCode? {
        self.sweep()
        guard var entry = self.appCodes[code] else { return nil }
        entry.attempts += 1
        guard entry.attempts <= Self.maxAttempts else {
            self.appCodes[code] = nil
            return nil
        }
        self.appCodes[code] = entry
        return SignInConfig.codeChallenge(for: verifier) == entry.codeChallenge ? entry : nil
    }

    func consumeAppCode(_ code: String) {
        self.appCodes[code] = nil
    }

    func holdForTwoFactor(_ who: PendingTwoFactor.Who, next: String, remember: Bool) -> String {
        self.sweep()
        let token = RandomToken.make()
        self.pending[token] = PendingTwoFactor(who: who, next: next, remember: remember,
                                               expires: Date().addingTimeInterval(Self.codeLifetime))
        return token
    }

    /// Whether a code is still awaited, without counting an attempt.
    func isPending(_ token: String) -> Bool {
        self.sweep()
        return self.pending[token] != nil
    }

    func pendingTwoFactor(_ token: String) -> PendingTwoFactor? {
        self.sweep()
        guard var entry = self.pending[token] else { return nil }
        entry.attempts += 1
        guard entry.attempts <= Self.maxAttempts else {
            self.pending[token] = nil
            return nil
        }
        self.pending[token] = entry
        return entry
    }

    /// Ends the wait for a code, keeping the session briefly for a repeated submission.
    func finishPending(_ token: String, refreshToken: String) {
        guard let entry = self.pending.removeValue(forKey: token) else { return }
        self.finished[token] = FinishedTwoFactor(refreshToken: refreshToken, next: entry.next, remember: entry.remember,
                                                 expires: Date().addingTimeInterval(Self.finishedGrace))
    }

    func finishedTwoFactor(_ token: String) -> FinishedTwoFactor? {
        self.sweep()
        return self.finished[token]
    }

    func issueLinkStart(userID: UUID) -> String {
        self.sweep()
        let ticket = RandomToken.make()
        self.linkStarts[ticket] = (userID, Date().addingTimeInterval(120))
        return ticket
    }

    func takeLinkStart(_ ticket: String) -> UUID? {
        self.sweep()
        return self.linkStarts.removeValue(forKey: ticket)?.userID
    }
}

// MARK: - Accounts

extension Accounts {
    /// The account a verified provider identity is connected to.
    func linkedUser(_ identity: VerifiedIdentity) async throws -> (UserRecord, IdentityRecord) {
        guard let record = try await IdentityRecord.query(on: self.db)
            .filter(\.$provider == identity.provider)
            .filter(\.$subject == identity.subject)
            .with(\.$user)
            .first()
        else {
            let name = identity.provider == .apple ? "Apple Account" : "Google account"
            throw AtticError(.identityNotLinked,
                             "That \(name) isn't connected to an account here yet. Sign in with your password, then connect it in Account.")
        }
        return (record.user, record)
    }

    /// Finishes a Google or Apple sign-in: the same checks as a password sign-in, then a
    /// new device and tokens.
    func signIn(
        identity record: IdentityRecord,
        totpCode: String?,
        deviceName: String,
        platform: DevicePlatform,
        ip: String,
    ) async throws -> TokenResponse {
        let user: UserRecord
        if let loaded = record.$user.value {
            user = loaded
        } else {
            user = try await record.$user.get(on: self.db)
        }
        guard user.status == .active else {
            throw AtticError(.forbidden, "This account is turned off. Ask the person who runs your Attic.")
        }
        try await self.checkTwoFactor(user, code: totpCode, limiterKey: "user:" + user.username)
        record.lastUsedAt = Date()
        try await record.update(on: self.db)
        await self.audit(user: user, action: "sign_in_\(record.provider.rawValue)",
                         detail: "\(platform.rawValue): \(deviceName)", ip: ip)
        return try await self.issueTokens(for: user, deviceName: deviceName, platform: platform)
    }

    /// Finishes a password sign-in that stopped for the authenticator code. The password was
    /// checked a moment ago, when the code was asked for.
    func finishPasswordSignIn(userID: UUID, code: String, deviceName: String, platform: DevicePlatform, ip: String) async throws -> TokenResponse {
        guard let user = try await UserRecord.find(userID, on: self.db) else { throw AtticError.unauthenticated }
        guard user.status == .active else {
            throw AtticError(.forbidden, "This account is turned off. Ask the person who runs your Attic.")
        }
        let key = "user:" + user.username
        try await self.checkTwoFactor(user, code: code, limiterKey: key)
        await self.app.signInLimiter.reset(key)
        await self.audit(user: user, action: "sign_in", detail: "\(platform.rawValue): \(deviceName)", ip: ip)
        return try await self.issueTokens(for: user, deviceName: deviceName, platform: platform)
    }

    /// Asks for and checks the authenticator code when two-factor is on.
    func checkTwoFactor(_ user: UserRecord, code: String?, limiterKey: String) async throws {
        guard let sealed = user.totpSecret else { return }
        guard let code, !code.isEmpty else {
            throw AtticError(.twoFactorRequired, "Enter the code from your authenticator app.")
        }
        let limiter = self.app.signInLimiter
        try await limiter.check(limiterKey)
        let secret = try self.app.identity.open(sealed)
        guard TOTP.verify(code, secret: secret) else {
            await limiter.recordFailure(limiterKey)
            throw AtticError(.notAuthenticated, "That code isn't right.")
        }
    }

    /// Connects a provider account to `user`. One provider account belongs to one person.
    @discardableResult
    func link(_ identity: VerifiedIdentity, to user: UserRecord, ip: String?) async throws -> IdentityRecord {
        let userID = try user.requireID()
        if let existing = try await IdentityRecord.query(on: self.db)
            .filter(\.$provider == identity.provider)
            .filter(\.$subject == identity.subject)
            .first()
        {
            guard existing.$user.id == userID else {
                throw AtticError(.nameTaken, "That account is already connected to someone else on this server.")
            }
            if let email = identity.email { existing.email = email }
            try await existing.update(on: self.db)
            return existing
        }
        let record = IdentityRecord(userID: userID, provider: identity.provider, subject: identity.subject, email: identity.email)
        try await record.create(on: self.db)
        await self.audit(user: user, action: "identity_linked", detail: identity.provider.rawValue, ip: ip)
        return record
    }

    func identities(of userID: UUID) async throws -> [IdentityDTO] {
        try await IdentityRecord.query(on: self.db)
            .filter(\.$user.$id == userID)
            .sort(\.$createdAt)
            .all()
            .map { try $0.dto() }
    }

    func unlink(_ id: UUID, from user: UserRecord, ip: String?) async throws {
        let userID = try user.requireID()
        guard let record = try await IdentityRecord.find(id, on: self.db), record.$user.id == userID else {
            throw AtticError.notFound("Sign-in method")
        }
        let others = try await IdentityRecord.query(on: self.db).filter(\.$user.$id == userID).count() - 1
        guard user.passwordHash != nil || others > 0 else {
            throw AtticError(.forbidden, "Set a password before removing your only way to sign in.")
        }
        try await record.delete(on: self.db)
        await self.audit(user: user, action: "identity_unlinked", detail: record.provider.rawValue, ip: ip)
    }
}
