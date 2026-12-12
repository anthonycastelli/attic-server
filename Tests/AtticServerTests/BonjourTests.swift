@testable import AtticServer
import Testing

@Suite struct BonjourTests {
    let service = BonjourService(
        instance: "Smith Family Attic (intersect)",
        host: "intersect.local",
        port: 8443,
        txt: ["id=7C9E6679-7425-40DE-944B-E07FC1F90AE7", "name=Smith Family Attic", "url=https://intersect.local:8443"],
    )

    /// A question as mDNSResponder or avahi sends it.
    static func query(_ name: String, type: UInt16, unicast: Bool = false) -> [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in name.split(separator: ".") {
            bytes.append(UInt8(label.utf8.count))
            bytes += Array(label.utf8)
        }
        bytes += [0, UInt8(type >> 8), UInt8(type & 0xFF), unicast ? 0x80 : 0, 1]
        return bytes
    }

    /// The service's answer to one question, decoded; nil when it has none.
    static func answer(_ service: BonjourService, _ name: String, type: UInt16, address: [UInt8]? = nil) throws -> Decoded? {
        let query = try #require(DNSMessage.parse(Self.query(name, type: type)))
        return try service.response(to: query, address: address).map(Decoded.init)
    }

    @Test func readsAQuestion() throws {
        let query = try #require(DNSMessage.parse(Self.query("_attic._tcp.local", type: 12, unicast: true)))
        #expect(!query.isResponse)
        #expect(query.questions == [DNSMessage.Question(name: BonjourService.serviceType, type: 12, wantsUnicast: true)])
    }

    @Test func followsCompressionPointers() throws {
        // Two questions; the second ends with a pointer to "_tcp.local" in the first.
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0]
        // Appended a piece at a time: one long `+` chain is too slow to type-check on Linux.
        func label(_ text: String) { bytes.append(UInt8(text.utf8.count)); bytes.append(contentsOf: Array(text.utf8)) }
        label("_attic")
        label("_tcp")
        label("local")
        bytes.append(contentsOf: [0, 0, 12, 0, 1] as [UInt8])
        label("_http")
        bytes.append(contentsOf: [0xC0, 19, 0, 12, 0, 1] as [UInt8])
        let query = try #require(DNSMessage.parse(bytes))
        #expect(query.questions.map(\.name.description) == ["_attic._tcp.local", "_http._tcp.local"])
    }

    @Test func rejectsMalformedPackets() {
        #expect(DNSMessage.parse([0, 0, 0]) == nil)
        // A pointer to itself.
        #expect(DNSMessage.parse([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12, 0, 12, 0, 1]) == nil)
        // A label running past the end.
        #expect(DNSMessage.parse([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 9, 65]) == nil)
    }

    @Test func encodesARecordByteForByte() {
        let record = DNSMessage.Record(name: DNSMessage.Name(["a", "local"]), data: .a([192, 168, 1, 20]), ttl: 120, isUnique: true)
        #expect(DNSMessage.response(answers: [record]) == [
            0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, // header: response, authoritative, one answer
            1, 97, 5, 108, 111, 99, 97, 108, 0, // a.local
            0, 1, 0x80, 1, // A, IN with cache-flush
            0, 0, 0, 120, // TTL
            0, 4, 192, 168, 1, 20,
        ])
    }

    @Test func answersABrowseWithTheWholeService() throws {
        let query = try #require(DNSMessage.parse(Self.query("_attic._tcp.local", type: 12)))
        let response = try #require(self.service.response(to: query, address: [192, 168, 1, 20]))
        let decoded = try Decoded(response)
        #expect(decoded.answers.map(\.type) == [12])
        #expect(decoded.answers[0].ptr == "Smith Family Attic (intersect)._attic._tcp.local")
        #expect(decoded.answers[0].cacheFlush == false)
        #expect(decoded.additionals.map(\.type) == [33, 16])
        let srv = decoded.additionals[0]
        #expect(srv.name == "Smith Family Attic (intersect)._attic._tcp.local")
        #expect(srv.srv?.port == 8443)
        #expect(srv.srv?.target == "intersect.local")
        #expect(srv.cacheFlush)
        #expect(srv.ttl == 120)
        #expect(decoded.additionals[1].txt == self.service.txt)
        #expect(decoded.additionals[1].ttl == 4500)
    }

    @Test func answersResolvesAndTypeEnumeration() throws {
        let instance = "Smith Family Attic (intersect)._attic._tcp.local"
        let srv = try #require(try Self.answer(self.service, instance, type: 33))
        #expect(srv.answers.map(\.type) == [33])
        let any = try #require(try Self.answer(self.service, instance.uppercased(), type: 255))
        #expect(any.answers.map(\.type) == [33, 16])
        let types = try #require(try Self.answer(self.service, "_services._dns-sd._udp.local", type: 12))
        #expect(types.answers.map(\.ptr) == ["_attic._tcp.local"])
    }

    @Test func ignoresOtherQuestionsAndResponses() throws {
        #expect(try Self.answer(self.service, "_http._tcp.local", type: 12) == nil)
        #expect(try Self.answer(self.service, "intersect.local", type: 1, address: [192, 168, 1, 20]) == nil)
        var response = Self.query("_attic._tcp.local", type: 12)
        response[2] = 0x84
        #expect(self.service.response(to: try #require(DNSMessage.parse(response)), address: nil) == nil)
    }

    @Test func answersForTheHostOnlyWhenNothingElseDoes() throws {
        var service = self.service
        service.host = "attic.local"
        service.answersForHost = true
        let a = try #require(try Self.answer(service, "attic.local", type: 1, address: [10, 0, 0, 5]))
        #expect(a.answers.map(\.a) == [[10, 0, 0, 5]])
        let browse = try #require(try Self.answer(service, "_attic._tcp.local", type: 12, address: [10, 0, 0, 5]))
        #expect(browse.additionals.map(\.type) == [33, 16, 1])
    }

    @Test func announcesAndSaysGoodbye() throws {
        let hello = try Decoded(self.service.announcement(address: nil))
        #expect(hello.answers.map(\.type) == [12, 33, 16])
        #expect(hello.answers.allSatisfy { $0.ttl > 0 })
        let goodbye = try Decoded(self.service.announcement(address: nil, goodbye: true))
        #expect(goodbye.answers.allSatisfy { $0.ttl == 0 })
    }

    @Test func compressesRepeatedNames() {
        let bytes = self.service.announcement(address: nil)
        let instance = Array("Smith Family Attic (intersect)".utf8)
        // The instance name is written once; the SRV and TXT records point back to it.
        #expect(bytes.indices.filter { Array(bytes[$0...].prefix(instance.count)) == instance }.count == 1)
    }

    @Test func keepsLabelsAndStringsWithinTheirLimits() throws {
        var service = self.service
        service.instance = String(repeating: "é", count: 40) // 80 bytes
        service.txt = ["name=" + String(repeating: "x", count: 300)]
        let decoded = try Decoded(service.announcement(address: nil))
        #expect(decoded.answers[0].ptr?.split(separator: ".").first?.utf8.count == 62)
        #expect(decoded.answers[2].txt?.first?.utf8.count == 255)
    }

    @Test func findsTheInterfaceAQuestionCameFrom() {
        let home = BonjourAdvertiser.Interface(name: "eth0", address: [192, 168, 1, 20], netmask: [255, 255, 255, 0])
        #expect(home.contains([192, 168, 1, 77]))
        #expect(!home.contains([192, 168, 2, 77]))
        #expect(!home.contains([]))
        #expect(BonjourAdvertiser.isTailscale("100.101.1.2"))
        #expect(!BonjourAdvertiser.isTailscale("100.1.1.2"))
    }
}

/// An independent reader for the records a response carries, so the tests don't check
/// the encoder against itself.
struct Decoded {
    struct Record {
        var name: String
        var type: UInt16
        var cacheFlush: Bool
        var ttl: UInt32
        var ptr: String?
        var srv: (port: UInt16, target: String)?
        var txt: [String]?
        var a: [UInt8]?
    }

    struct Malformed: Error {}

    var answers: [Record] = []
    var additionals: [Record] = []
    private let bytes: [UInt8]

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        guard bytes.count >= 12, bytes[2] & 0x80 != 0 else { throw Malformed() }
        func count(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        var offset = 12
        for _ in 0 ..< count(4) {
            _ = try self.name(&offset)
            offset += 4
        }
        for index in 0 ..< count(6) + count(8) + count(10) {
            let record = try self.record(&offset)
            if index < count(6) { self.answers.append(record) } else { self.additionals.append(record) }
        }
        guard offset == bytes.count else { throw Malformed() }
    }

    private func u16(_ at: Int) -> UInt16 { UInt16(self.bytes[at]) << 8 | UInt16(self.bytes[at + 1]) }

    private func name(_ offset: inout Int) throws -> String {
        var labels: [String] = []
        var position = offset
        var jumped = false
        while true {
            guard position < self.bytes.count else { throw Malformed() }
            let length = Int(self.bytes[position])
            if length == 0 { position += 1; break }
            if length & 0xC0 == 0xC0 {
                if !jumped { offset = position + 2 }
                jumped = true
                position = (length & 0x3F) << 8 | Int(self.bytes[position + 1])
                continue
            }
            labels.append(String(decoding: self.bytes[(position + 1) ..< (position + 1 + length)], as: UTF8.self))
            position += 1 + length
        }
        if !jumped { offset = position }
        return labels.joined(separator: ".")
    }

    private func record(_ offset: inout Int) throws -> Record {
        let name = try self.name(&offset)
        let type = self.u16(offset)
        let rawClass = self.u16(offset + 2)
        let ttl = UInt32(self.u16(offset + 4)) << 16 | UInt32(self.u16(offset + 6))
        let length = Int(self.u16(offset + 8))
        offset += 10
        let end = offset + length
        var record = Record(name: name, type: type, cacheFlush: rawClass & 0x8000 != 0, ttl: ttl)
        guard rawClass & 0x7FFF == 1 else { throw Malformed() }
        var position = offset
        switch type {
        case 12: record.ptr = try self.name(&position)
        case 33:
            let port = self.u16(offset + 4)
            position = offset + 6
            record.srv = (port, try self.name(&position))
        case 16:
            var strings: [String] = []
            while position < end {
                let count = Int(self.bytes[position])
                strings.append(String(decoding: self.bytes[(position + 1) ..< (position + 1 + count)], as: UTF8.self))
                position += 1 + count
            }
            record.txt = strings
        case 1:
            record.a = Array(self.bytes[offset ..< end])
            position = end
        default: throw Malformed()
        }
        guard position == end else { throw Malformed() }
        offset = end
        return record
    }
}
