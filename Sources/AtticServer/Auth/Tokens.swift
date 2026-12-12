import Crypto
import Foundation
import JWT
import Vapor

/// What a token lets its holder do. The apps get `full`; MCP clients get what the user
/// granted on the consent screen.
enum Scope: String, Codable, Sendable, CaseIterable {
    case read
    case write
    case share
    case admin
    /// The Mac, iOS and web apps: everything the user's role allows.
    case full

    static func parse(_ string: String?) -> Set<Scope> {
        Set((string ?? "").split(separator: " ").compactMap { Scope(rawValue: String($0)) })
    }

    static func format(_ scopes: Set<Scope>) -> String {
        scopes.map(\.rawValue).sorted().joined(separator: " ")
    }
}

/// A short-lived access token: 15 minutes.
struct AccessPayload: JWTPayload {
    var sub: SubjectClaim
    /// The device (or MCP client) record the token belongs to.
    var did: String
    var scp: String
    var exp: ExpirationClaim
    var iat: IssuedAtClaim

    static let lifetime: TimeInterval = 15 * 60

    func verify(using _: some JWTAlgorithm) async throws {
        try self.exp.verifyNotExpired()
    }
}

enum RandomToken {
    /// 128 bits or more of randomness, base64url without padding.
    static func make(bytes: Int = 32) -> String {
        let data = Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max) })
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Share link tokens: 128 bits in base62, 22 characters.
    static func shareToken() -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return String((0..<22).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    /// The code after a short domain, like bit.ly's: 62⁶, about 57 billion. Guessing is
    /// rate limited, and a link can still have a password or need sign-in.
    static func shortCode() -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return String((0..<ShortLinks.codeLength).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    /// Invite codes people may type: `ABCD-EFGH`, no look-alike letters.
    static func inviteCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let raw = String((0..<8).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
        return raw.prefix(4) + "-" + raw.suffix(4)
    }

    /// Stored instead of the token itself: refresh tokens, invite codes, setup tokens.
    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedInvite(_ code: String) -> String {
        let letters = code.uppercased().filter { $0.isLetter || $0.isNumber }
        guard letters.count == 8 else { return code.uppercased() }
        return letters.prefix(4) + "-" + letters.suffix(4)
    }

    /// Compares two secrets without leaking where they differ.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices {
            difference |= a[index] ^ b[index]
        }
        return difference == 0
    }
}
