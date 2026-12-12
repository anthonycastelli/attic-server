@testable import AtticServer
import Testing

@Suite struct QRCodeTests {
    @Test func sizesFollowTheTextLength() throws {
        #expect(try #require(QRCode("hello")).size == 21)
        // A typical authenticator address (about 130 characters) fits in version 8.
        let otp = "otpauth://totp/Attic%20Smith%20Family%20Attic:owner?secret=ABCDEFGHIJKLMNOPQRSTUVWXYZ234567&issuer=Attic%20Smith%20Family%20Attic"
        let code = try #require(QRCode(otp))
        #expect(code.size == 49)
        #expect(QRCode(String(repeating: "x", count: 214)) == nil)
    }

    @Test func drawsTheFinderPatterns() throws {
        let code = try #require(QRCode("attic"))
        // Each corner square: dark ring, light ring, dark centre.
        for (x, y) in [(0, 0), (code.size - 7, 0), (0, code.size - 7)] {
            #expect(code.modules[y][x])
            #expect(!code.modules[y + 1][x + 1])
            #expect(code.modules[y + 3][x + 3])
        }
        #expect(code.svg().hasPrefix("<svg"))
    }
}
