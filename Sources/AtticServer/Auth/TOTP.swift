import Crypto
import Foundation

/// Time-based one-time passwords (RFC 6238): 6 digits, 30-second steps, SHA-1, as every
/// authenticator app expects.
enum TOTP {
    static func makeSecret() -> String {
        Base32.encode(Data((0..<20).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func code(secret: String, at date: Date = Date()) -> String? {
        guard let key = Base32.decode(secret) else { return nil }
        let counter = UInt64(date.timeIntervalSince1970 / 30)
        return self.code(key: key, counter: counter)
    }

    static func code(key: Data, counter: UInt64) -> String {
        var big = counter.bigEndian
        let message = Data(bytes: &big, count: 8)
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: key)))
        let offset = Int(mac[mac.count - 1] & 0x0F)
        let value = (UInt32(mac[offset] & 0x7F) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        return String(format: "%06d", value % 1_000_000)
    }

    /// Accepts the current step and one either side, for clock drift.
    static func verify(_ code: String, secret: String, at date: Date = Date()) -> Bool {
        guard let key = Base32.decode(secret) else { return false }
        let counter = Int64(date.timeIntervalSince1970 / 30)
        let trimmed = code.filter(\.isNumber)
        return (-1...1).contains { delta in
            RandomToken.constantTimeEquals(self.code(key: key, counter: UInt64(counter + Int64(delta))), trimmed)
        }
    }

    static func provisioningURL(secret: String, account: String, issuer: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let label = "\(issuer):\(account)".addingPercentEncoding(withAllowedCharacters: allowed) ?? account
        let issuerParam = issuer.addingPercentEncoding(withAllowedCharacters: allowed) ?? issuer
        return "otpauth://totp/\(label)?secret=\(secret)&issuer=\(issuerParam)&algorithm=SHA1&digits=6&period=30"
    }
}

enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ data: Data) -> String {
        var output = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                output.append(self.alphabet[Int((buffer >> UInt32(bits - 5)) & 31)])
                bits -= 5
            }
        }
        if bits > 0 {
            output.append(self.alphabet[Int((buffer << UInt32(5 - bits)) & 31)])
        }
        return output
    }

    static func decode(_ string: String) -> Data? {
        var buffer: UInt32 = 0
        var bits = 0
        var output = Data()
        for character in string.uppercased() where character != "=" && character != " " {
            guard let index = self.alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | UInt32(index)
            bits += 5
            if bits >= 8 {
                output.append(UInt8((buffer >> UInt32(bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return output
    }
}
