import Foundation

/// The little of the DNS wire format (RFC 1035) that Multicast DNS service discovery needs
/// (RFC 6762, 6763): reading questions and writing PTR, SRV, TXT and A answers.
enum DNSMessage {
    enum RecordType: UInt16 {
        case a = 1
        case ptr = 12
        case txt = 16
        case srv = 33
        case any = 255
    }

    static let classIN: UInt16 = 1
    /// The top bit of a question's class asks for a unicast reply; of a record's class, it
    /// says the record replaces what a cache holds for that name (a "unique" record).
    static let topBit: UInt16 = 0x8000

    /// A name as its labels, so a label may hold a dot (an instance like "Mum's Attic v.2").
    struct Name: Hashable, Sendable, CustomStringConvertible {
        var labels: [String]

        init(_ labels: [String]) { self.labels = labels }
        init(dotted: String) { self.labels = dotted.split(separator: ".").map(String.init) }

        /// DNS names compare without regard to ASCII case.
        func matches(_ other: Name) -> Bool {
            self.labels.count == other.labels.count
                && zip(self.labels, other.labels).allSatisfy { $0.lowercased() == $1.lowercased() }
        }

        var description: String { self.labels.joined(separator: ".") }
    }

    struct Question: Equatable, Sendable {
        var name: Name
        var type: UInt16
        var wantsUnicast = false
    }

    struct Query: Equatable, Sendable {
        var id: UInt16
        var isResponse: Bool
        var questions: [Question]
    }

    struct Record: Equatable, Sendable {
        enum Data: Equatable, Sendable {
            case ptr(Name)
            case srv(port: UInt16, target: Name)
            case txt([String])
            case a([UInt8])

            var type: RecordType {
                switch self {
                case .ptr: .ptr
                case .srv: .srv
                case .txt: .txt
                case .a: .a
                }
            }
        }

        var name: Name
        var data: Data
        var ttl: UInt32
        /// Unique records carry the cache-flush bit; shared ones (PTR) don't.
        var isUnique: Bool

        var type: RecordType { self.data.type }

        func answers(_ question: Question) -> Bool {
            (question.type == RecordType.any.rawValue || question.type == self.type.rawValue)
                && question.name.matches(self.name)
        }
    }

    // MARK: - Reading

    /// Reads a message's header and questions; nil for anything malformed.
    static func parse(_ bytes: [UInt8]) -> Query? {
        var reader = Reader(bytes: bytes)
        guard let id = reader.uint16(), let flags = reader.uint16(), let questionCount = reader.uint16(),
              reader.uint16() != nil, reader.uint16() != nil, reader.uint16() != nil
        else { return nil }
        var questions: [Question] = []
        for _ in 0 ..< questionCount {
            guard let name = reader.name(), let type = reader.uint16(), let rawClass = reader.uint16() else { return nil }
            guard rawClass & ~self.topBit == self.classIN || rawClass & ~self.topBit == 255 else { continue }
            questions.append(Question(name: name, type: type, wantsUnicast: rawClass & self.topBit != 0))
        }
        return Query(id: id, isResponse: flags & 0x8000 != 0, questions: questions)
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func uint16() -> UInt16? {
            guard self.offset + 2 <= self.bytes.count else { return nil }
            defer { self.offset += 2 }
            return UInt16(self.bytes[self.offset]) << 8 | UInt16(self.bytes[self.offset + 1])
        }

        /// Follows compression pointers, which always point backwards, so a loop can't form.
        mutating func name() -> Name? {
            var labels: [String] = []
            var position = self.offset
            var end: Int?
            while true {
                guard position < self.bytes.count else { return nil }
                let length = Int(self.bytes[position])
                if length == 0 {
                    position += 1
                    break
                }
                if length & 0xC0 == 0xC0 {
                    guard position + 1 < self.bytes.count else { return nil }
                    let target = (length & 0x3F) << 8 | Int(self.bytes[position + 1])
                    guard target < position else { return nil }
                    if end == nil { end = position + 2 }
                    position = target
                    continue
                }
                guard length <= 63, position + 1 + length <= self.bytes.count else { return nil }
                labels.append(String(decoding: self.bytes[(position + 1) ..< (position + 1 + length)], as: UTF8.self))
                position += 1 + length
            }
            self.offset = end ?? position
            return Name(labels)
        }
    }

    // MARK: - Writing

    /// A response. Multicast ones have ID 0 and no questions; a reply to a one-shot
    /// ("legacy unicast") query echoes its ID and questions.
    static func response(
        id: UInt16 = 0,
        questions: [Question] = [],
        answers: [Record],
        additionals: [Record] = [],
    ) -> [UInt8] {
        var writer = Writer()
        writer.uint16(id)
        writer.uint16(0x8400) // A response, authoritative.
        writer.uint16(UInt16(questions.count))
        writer.uint16(UInt16(answers.count))
        writer.uint16(0)
        writer.uint16(UInt16(additionals.count))
        for question in questions {
            writer.name(question.name)
            writer.uint16(question.type)
            writer.uint16(self.classIN)
        }
        for record in answers + additionals {
            writer.record(record)
        }
        return writer.bytes
    }

    private struct Writer {
        var bytes: [UInt8] = []
        /// Where each name suffix was first written, for compression pointers.
        var offsets: [[String]: Int] = [:]

        mutating func uint16(_ value: UInt16) {
            self.bytes += [UInt8(value >> 8), UInt8(value & 0xFF)]
        }

        mutating func uint32(_ value: UInt32) {
            self.bytes += [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }

        mutating func name(_ name: Name) {
            var labels = name.labels.map { DNSMessage.label($0) }
            while !labels.isEmpty {
                let key = labels.map { $0.lowercased() }
                if let offset = self.offsets[key], offset < 0x3FFF {
                    self.uint16(0xC000 | UInt16(offset))
                    return
                }
                self.offsets[key] = self.bytes.count
                let label = Array(labels.removeFirst().utf8)
                self.bytes.append(UInt8(label.count))
                self.bytes += label
            }
            self.bytes.append(0)
        }

        mutating func record(_ record: Record) {
            self.name(record.name)
            self.uint16(record.type.rawValue)
            self.uint16(DNSMessage.classIN | (record.isUnique ? DNSMessage.topBit : 0))
            self.uint32(record.ttl)
            let lengthAt = self.bytes.count
            self.uint16(0)
            switch record.data {
            case let .ptr(target):
                self.name(target)
            case let .srv(port, target):
                self.uint16(0) // priority
                self.uint16(0) // weight
                self.uint16(port)
                self.name(target)
            case let .txt(strings):
                // An empty TXT record is one empty string (RFC 6763 §6.1).
                for string in strings.isEmpty ? [""] : strings {
                    let bytes = Array(DNSMessage.truncated(string, to: 255).utf8)
                    self.bytes.append(UInt8(bytes.count))
                    self.bytes += bytes
                }
            case let .a(address):
                self.bytes += address.prefix(4)
            }
            let length = self.bytes.count - lengthAt - 2
            self.bytes[lengthAt] = UInt8(length >> 8)
            self.bytes[lengthAt + 1] = UInt8(length & 0xFF)
        }
    }

    /// A label is at most 63 bytes.
    static func label(_ text: String) -> String {
        self.truncated(text, to: 63)
    }

    /// Cuts at a character boundary so no character is split.
    static func truncated(_ text: String, to limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var result = ""
        for character in text {
            guard result.utf8.count + String(character).utf8.count <= limit else { break }
            result.append(character)
        }
        return result
    }
}
