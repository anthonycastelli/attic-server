import Foundation

/// A small QR code encoder (byte mode, error correction level M, versions 1 to 10), enough for
/// an authenticator's otpauth:// address. Drawn as SVG so setup works with no internet access.
/// Follows ISO/IEC 18004; the structure mirrors Project Nayuki's reference encoder.
struct QRCode {
    let size: Int
    private(set) var modules: [[Bool]]
    private var isFunction: [[Bool]]

    /// Error correction codewords per block and the blocks' count, level M, versions 1 to 10.
    private static let eccPerBlock = [10, 16, 26, 18, 24, 16, 18, 22, 22, 26]
    private static let blockCount = [1, 1, 1, 2, 2, 4, 4, 4, 5, 5]
    private static let alignment: [[Int]] = [
        [], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50],
    ]

    /// Nil when the text is too long for version 10 (213 bytes).
    init?(_ text: String) {
        let data = Array(text.utf8)
        guard let version = (1...10).first(where: { Self.dataCodewords($0) * 8 >= 4 + ($0 < 10 ? 8 : 16) + data.count * 8 }) else { return nil }
        self.size = version * 4 + 17
        self.modules = Array(repeating: Array(repeating: false, count: self.size), count: self.size)
        self.isFunction = self.modules

        // Data bits: mode, length, bytes, terminator, then pad bytes.
        var bits: [Bool] = []
        func append(_ value: Int, _ count: Int) { for i in stride(from: count - 1, through: 0, by: -1) { bits.append((value >> i) & 1 == 1) } }
        append(0b0100, 4)
        append(data.count, version < 10 ? 8 : 16)
        for byte in data { append(Int(byte), 8) }
        let capacity = Self.dataCodewords(version) * 8
        append(0, min(4, capacity - bits.count))
        append(0, (8 - bits.count % 8) % 8)
        var pad = 0xEC
        while bits.count < capacity { append(pad, 8); pad ^= 0xEC ^ 0x11 }
        var codewords = [UInt8](repeating: 0, count: bits.count / 8)
        for (i, bit) in bits.enumerated() where bit { codewords[i >> 3] |= 1 << (7 - UInt8(i & 7)) }

        self.drawFunctionPatterns(version)
        self.drawCodewords(Self.interleave(codewords, version: version))

        // Keep the mask with the lowest penalty.
        var best = 0
        var lowest = Int.max
        for mask in 0..<8 {
            self.applyMask(mask)
            self.drawFormat(mask)
            let penalty = self.penalty()
            if penalty < lowest { lowest = penalty; best = mask }
            self.applyMask(mask)
        }
        self.applyMask(best)
        self.drawFormat(best)
    }

    /// The code as an SVG image with a four-module quiet zone.
    func svg(dark: String = "#0F1228", light: String = "#FFFFFF") -> String {
        let full = self.size + 8
        var path = ""
        for y in 0..<self.size {
            for x in 0..<self.size where self.modules[y][x] { path += "M\(x + 4) \(y + 4)h1v1h-1z" }
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(full) \(full)" shape-rendering="crispEdges">\
        <rect width="\(full)" height="\(full)" fill="\(light)"/><path d="\(path)" fill="\(dark)"/></svg>
        """
    }

    /// The SVG as a data: address for an `<img>`.
    func dataURL() -> String {
        "data:image/svg+xml;base64," + Data(self.svg().utf8).base64EncodedString()
    }

    // MARK: Layout

    private static func rawModules(_ version: Int) -> Int {
        var result = (16 * version + 128) * version + 64
        if version >= 2 {
            let align = version / 7 + 2
            result -= (25 * align - 10) * align - 55
            if version >= 7 { result -= 36 }
        }
        return result
    }

    private static func dataCodewords(_ version: Int) -> Int {
        self.rawModules(version) / 8 - self.eccPerBlock[version - 1] * self.blockCount[version - 1]
    }

    private mutating func set(_ x: Int, _ y: Int, _ dark: Bool) {
        self.modules[y][x] = dark
        self.isFunction[y][x] = true
    }

    private mutating func drawFunctionPatterns(_ version: Int) {
        for i in 0..<self.size {
            self.set(6, i, i % 2 == 0)
            self.set(i, 6, i % 2 == 0)
        }
        for (cx, cy) in [(3, 3), (self.size - 4, 3), (3, self.size - 4)] {
            for dy in -4...4 {
                for dx in -4...4 {
                    let x = cx + dx, y = cy + dy
                    guard (0..<self.size).contains(x), (0..<self.size).contains(y) else { continue }
                    let distance = max(abs(dx), abs(dy))
                    self.set(x, y, distance != 2 && distance != 4)
                }
            }
        }
        let positions = Self.alignment[version - 1]
        for (i, ay) in positions.enumerated() {
            for (j, ax) in positions.enumerated() {
                let last = positions.count - 1
                if (i == 0 && j == 0) || (i == 0 && j == last) || (i == last && j == 0) { continue }
                for dy in -2...2 { for dx in -2...2 { self.set(ax + dx, ay + dy, max(abs(dx), abs(dy)) != 1) } }
            }
        }
        self.drawFormat(0)
        if version >= 7 {
            var remainder = version
            for _ in 0..<12 { remainder = (remainder << 1) ^ ((remainder >> 11) * 0x1F25) }
            let bits = version << 12 | remainder
            for i in 0..<18 {
                let bit = (bits >> i) & 1 == 1
                let a = self.size - 11 + i % 3, b = i / 3
                self.set(a, b, bit)
                self.set(b, a, bit)
            }
        }
    }

    private mutating func drawFormat(_ mask: Int) {
        // Level M is 0b00.
        let data = mask
        var remainder = data
        for _ in 0..<10 { remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537) }
        let bits = (data << 10 | remainder) ^ 0x5412
        func bit(_ i: Int) -> Bool { (bits >> i) & 1 == 1 }
        for i in 0...5 { self.set(8, i, bit(i)) }
        self.set(8, 7, bit(6))
        self.set(8, 8, bit(7))
        self.set(7, 8, bit(8))
        for i in 9..<15 { self.set(14 - i, 8, bit(i)) }
        for i in 0..<8 { self.set(self.size - 1 - i, 8, bit(i)) }
        for i in 8..<15 { self.set(8, self.size - 15 + i, bit(i)) }
        self.set(8, self.size - 8, true)
    }

    private mutating func drawCodewords(_ data: [UInt8]) {
        var i = 0
        var right = self.size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for vertical in 0..<self.size {
                for j in 0..<2 {
                    let x = right - j
                    let upward = (right + 1) & 2 == 0
                    let y = upward ? self.size - 1 - vertical : vertical
                    if !self.isFunction[y][x], i < data.count * 8 {
                        self.modules[y][x] = (data[i >> 3] >> (7 - UInt8(i & 7))) & 1 == 1
                        i += 1
                    }
                }
            }
            right -= 2
        }
    }

    private mutating func applyMask(_ mask: Int) {
        for y in 0..<self.size {
            for x in 0..<self.size where !self.isFunction[y][x] {
                let flip: Bool
                switch mask {
                case 0: flip = (x + y) % 2 == 0
                case 1: flip = y % 2 == 0
                case 2: flip = x % 3 == 0
                case 3: flip = (x + y) % 3 == 0
                case 4: flip = (x / 3 + y / 2) % 2 == 0
                case 5: flip = x * y % 2 + x * y % 3 == 0
                case 6: flip = (x * y % 2 + x * y % 3) % 2 == 0
                default: flip = ((x + y) % 2 + x * y % 3) % 2 == 0
                }
                if flip { self.modules[y][x].toggle() }
            }
        }
    }

    /// Runs, 2×2 blocks and dark balance. Any mask decodes; this only picks a cleaner one.
    private func penalty() -> Int {
        var result = 0
        for line in 0..<self.size {
            for horizontal in [true, false] {
                var run = 1
                for k in 1..<self.size {
                    let current = horizontal ? self.modules[line][k] : self.modules[k][line]
                    let previous = horizontal ? self.modules[line][k - 1] : self.modules[k - 1][line]
                    if current == previous {
                        run += 1
                        if run == 5 { result += 3 } else if run > 5 { result += 1 }
                    } else {
                        run = 1
                    }
                }
            }
        }
        for y in 0..<self.size - 1 {
            for x in 0..<self.size - 1 {
                let c = self.modules[y][x]
                if c == self.modules[y][x + 1], c == self.modules[y + 1][x], c == self.modules[y + 1][x + 1] { result += 3 }
            }
        }
        let dark = self.modules.reduce(0) { $0 + $1.filter { $0 }.count }
        let total = self.size * self.size
        result += (abs(dark * 20 - total * 10) + total - 1) / total * 10 - 10
        return result
    }

    // MARK: Error correction

    private static func interleave(_ data: [UInt8], version: Int) -> [UInt8] {
        let blocks = self.blockCount[version - 1]
        let eccLength = self.eccPerBlock[version - 1]
        let raw = self.rawModules(version) / 8
        let shortBlocks = blocks - raw % blocks
        let shortLength = raw / blocks
        let divisor = self.divisor(eccLength)
        var all: [[UInt8]] = []
        var k = 0
        for i in 0..<blocks {
            let length = shortLength - eccLength + (i < shortBlocks ? 0 : 1)
            var block = Array(data[k..<k + length])
            k += length
            let ecc = self.remainder(block, divisor)
            if i < shortBlocks { block.append(0) }
            all.append(block + ecc)
        }
        var result: [UInt8] = []
        for i in 0..<all[0].count {
            for (j, block) in all.enumerated() where i != shortLength - eccLength || j >= shortBlocks {
                result.append(block[i])
            }
        }
        return result
    }

    private static func multiply(_ x: UInt8, _ y: UInt8) -> UInt8 {
        var z = 0
        for i in stride(from: 7, through: 0, by: -1) {
            z = (z << 1) ^ ((z >> 7) * 0x11D)
            z ^= Int((y >> UInt8(i)) & 1) * Int(x)
        }
        return UInt8(z)
    }

    private static func divisor(_ degree: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: degree)
        result[degree - 1] = 1
        var root: UInt8 = 1
        for _ in 0..<degree {
            for j in 0..<degree {
                result[j] = self.multiply(result[j], root)
                if j + 1 < degree { result[j] ^= result[j + 1] }
            }
            root = self.multiply(root, 0x02)
        }
        return result
    }

    private static func remainder(_ data: [UInt8], _ divisor: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: divisor.count)
        for byte in data {
            let factor = byte ^ result.removeFirst()
            result.append(0)
            for i in 0..<result.count { result[i] ^= self.multiply(divisor[i], factor) }
        }
        return result
    }
}
