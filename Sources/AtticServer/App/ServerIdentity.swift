import Crypto
import Foundation

/// Generated on first start and kept in `/system/identity.json`: the server's ID and the
/// keys it signs tokens and encrypts stored secrets with. Losing it signs everyone out.
public struct ServerIdentity: Codable, Sendable {
    public var serverID: UUID
    /// HMAC key for access tokens, base64.
    public var signingKey: String
    /// AES-GCM key for secrets kept in the database (Cloudflare token, SMTP password), base64.
    public var encryptionKey: String
    public var createdAt: Date

    public static func loadOrCreate(at path: String) throws -> ServerIdentity {
        let url = URL(fileURLWithPath: path)
        if let data = try? Data(contentsOf: url) {
            return try JSONDecoder().decode(ServerIdentity.self, from: data)
        }
        let identity = ServerIdentity(
            serverID: UUID(),
            signingKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() },
            encryptionKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() },
            createdAt: Date(),
        )
        let data = try JSONEncoder().encode(identity)
        try data.write(to: url, options: .atomic)
        // Only the service account may read it.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return identity
    }

    public static func ephemeral() -> ServerIdentity {
        ServerIdentity(
            serverID: UUID(),
            signingKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() },
            encryptionKey: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() },
            createdAt: Date(),
        )
    }

    var encryptionSymmetricKey: SymmetricKey {
        SymmetricKey(data: Data(base64Encoded: self.encryptionKey) ?? Data())
    }

    /// Encrypts a secret for storage. Returns base64 of the AES-GCM combined box.
    public func seal(_ plaintext: String) throws -> String {
        let box = try AES.GCM.seal(Data(plaintext.utf8), using: self.encryptionSymmetricKey)
        guard let combined = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return combined.base64EncodedString()
    }

    public func open(_ sealed: String) throws -> String {
        guard let data = Data(base64Encoded: sealed) else { throw CryptoKitError.incorrectParameterSize }
        let box = try AES.GCM.SealedBox(combined: data)
        let plain = try AES.GCM.open(box, using: self.encryptionSymmetricKey)
        return String(decoding: plain, as: UTF8.self)
    }
}

extension ServerIdentity {
    /// A key for signing web cookies, derived from the token key so the two never sign the
    /// same kind of message.
    var signingKeyData: Data {
        let base = Data(base64Encoded: self.signingKey) ?? Data()
        return Data(SHA256.hash(data: Data("attic-web-cookie".utf8) + base))
    }
}
