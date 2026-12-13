import Crypto
import CryptoExtras
import Foundation

/// The `.atticmove` file: what a new NAS needs besides the files themselves (the index,
/// the server's keys and the HTTPS and Tailscale state), sealed with a passphrase.
///
/// Layout: a magic line, a plain JSON header, then the archive in AES-GCM chunks. The key
/// comes from the passphrase through scrypt. Each chunk's associated data binds the header,
/// the chunk's number and whether it's the last, so a reordered, cut-short or edited file
/// fails to open rather than restoring part of a server.
///
/// The archive inside is a run of entries (name, size, bytes), `manifest.json` first. The
/// manifest lists every other entry with its size and SHA-256.
enum MoveBundle {
    static let magic = Data("ATTICMOVE1\n".utf8)
    static let fileExtension = "atticmove"
    static let chunkSize = 1 << 20
    static let minimumPassphraseLength = 10

    /// Shown before the passphrase is entered, so a restore page can say which server and
    /// when. Everything here is also bound into every chunk.
    struct Header: Codable, Equatable, Sendable {
        var format = 1
        var serverName: String
        var createdAt: Date
        var atticVersion: String
        var kdf: KDFParameters
        /// An HMAC of a fixed string with the key, so a wrong passphrase is told apart from
        /// a damaged file. It says no more about the passphrase than the sealed chunks do.
        var keyCheck: String?

        static func keyCheck(_ key: SymmetricKey) -> String {
            Data(HMAC<SHA256>.authenticationCode(for: Data("attic-move-key-check".utf8), using: key)).prefix(16).base64EncodedString()
        }
    }

    struct KDFParameters: Codable, Equatable, Sendable {
        var name = "scrypt"
        var salt: String
        /// scrypt's N, r and p. N = 2^17 with r = 8 needs 128 MB, which any NAS has.
        var n: Int
        var r: Int
        var p: Int

        static func fresh(cheap: Bool = false) -> KDFParameters {
            var salt = [UInt8](repeating: 0, count: 16)
            for index in salt.indices { salt[index] = UInt8.random(in: .min ... .max) }
            return KDFParameters(salt: Data(salt).base64EncodedString(), n: cheap ? 1 << 10 : 1 << 17, r: 8, p: 1)
        }

        func key(for passphrase: String) throws -> SymmetricKey {
            guard self.name == "scrypt", let salt = Data(base64Encoded: self.salt),
                  self.n >= 1 << 10, self.n <= 1 << 20, self.n & (self.n - 1) == 0, (1 ... 16).contains(self.r), (1 ... 4).contains(self.p)
            else { throw MoveError.unreadable("The file's key settings aren't ones Attic makes.") }
            return try KDF.Scrypt.deriveKey(
                from: Data(passphrase.utf8), salt: salt, outputByteCount: 32,
                rounds: self.n, blockSize: self.r, parallelism: self.p, maxMemory: 128 * self.r * self.n * 2,
            )
        }
    }

    struct Manifest: Codable, Equatable, Sendable {
        struct Entry: Codable, Equatable, Sendable {
            var name: String
            var size: Int64
            var sha256: String
        }

        struct Counts: Codable, Equatable, Sendable {
            var people = 0
            var devices = 0
            var files = 0
            var folders = 0
            var bytes: Int64 = 0
            var versions = 0
            var shareLinks = 0
        }

        var format = 1
        var serverID: UUID
        var serverName: String
        var atticVersion: String
        var createdAt: Date
        /// Every schema migration the index has had, so an older Attic can refuse it.
        var migrations: [String]
        var counts: Counts
        var lanURL: String?
        var remoteURL: String?
        var homeNetworkMode: String
        /// The old NAS's name for the home address, when it's the server's own `.local` name.
        var localName: String?
        var entries: [Entry]
    }

    // MARK: Writing

    /// Writes `files` (archive name → path on disk) to `destination`, manifest first.
    static func write(
        to destination: String, passphrase: String, header: Header, manifest: Manifest, files: [(name: String, path: String)],
    ) throws {
        guard passphrase.count >= Self.minimumPassphraseLength else {
            throw MoveError.refused("Choose a passphrase of at least \(Self.minimumPassphraseLength) characters.")
        }
        let key = try header.kdf.key(for: passphrase)
        var header = header
        header.keyCheck = Header.keyCheck(key)
        let headerData = try Self.encoder.encode(header)
        let partial = destination + ".partial"
        try? FileManager.default.removeItem(atPath: partial)
        guard FileManager.default.createFile(atPath: partial, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: partial)
        else { throw MoveError.refused("Couldn't write \(partial).") }
        do {
            try handle.write(contentsOf: Self.magic)
            try handle.write(contentsOf: Self.bigEndian(UInt32(headerData.count)))
            try handle.write(contentsOf: headerData)
            let sealer = ChunkSealer(handle: handle, key: key, headerDigest: Data(SHA256.hash(data: headerData)))
            var manifest = manifest
            manifest.entries = try files.map { file in
                try Entry.validate(file.name)
                let (size, digest) = try Self.measure(file.path)
                return Manifest.Entry(name: file.name, size: size, sha256: digest)
            }
            try Self.writeEntry(name: "manifest.json", data: Self.encoder.encode(manifest), to: sealer)
            for file in files {
                try Self.writeEntry(name: file.name, path: file.path, to: sealer)
            }
            try sealer.finish()
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(atPath: partial)
            throw error
        }
        try? FileManager.default.removeItem(atPath: destination)
        try FileManager.default.moveItem(atPath: partial, toPath: destination)
    }

    private static func writeEntry(name: String, data: Data, to sealer: ChunkSealer) throws {
        try sealer.append(Self.entryHead(name: name, size: Int64(data.count)))
        try sealer.append(data)
    }

    private static func writeEntry(name: String, path: String, to sealer: ChunkSealer) throws {
        guard let input = FileHandle(forReadingAtPath: path) else { throw MoveError.refused("Couldn't read \(path).") }
        defer { try? input.close() }
        let size = try (FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        try sealer.append(Self.entryHead(name: name, size: size))
        var written: Int64 = 0
        while let piece = try input.read(upToCount: Self.chunkSize), !piece.isEmpty {
            written += Int64(piece.count)
            guard written <= size else { throw MoveError.refused("\(path) changed while it was being saved.") }
            try sealer.append(piece)
        }
        guard written == size else { throw MoveError.refused("\(path) changed while it was being saved.") }
    }

    private static func entryHead(name: String, size: Int64) -> Data {
        let nameData = Data(name.utf8)
        return Self.bigEndian(UInt16(nameData.count)) + nameData + Self.bigEndian(UInt64(size))
    }

    static func measure(_ path: String) throws -> (Int64, String) {
        guard let input = FileHandle(forReadingAtPath: path) else { throw MoveError.refused("Couldn't read \(path).") }
        defer { try? input.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while let piece = try input.read(upToCount: Self.chunkSize), !piece.isEmpty {
            hash.update(data: piece)
            size += Int64(piece.count)
        }
        return (size, Self.hex(hash.finalize()))
    }

    // MARK: Reading

    /// Reads just the header: no passphrase needed.
    static func readHeader(at path: String) throws -> Header {
        guard let handle = FileHandle(forReadingAtPath: path) else { throw MoveError.unreadable("Couldn't open \(path).") }
        defer { try? handle.close() }
        return try Self.readHeader(from: handle).header
    }

    private static func readHeader(from handle: FileHandle) throws -> (header: Header, data: Data) {
        guard try handle.read(upToCount: Self.magic.count) == Self.magic else {
            throw MoveError.unreadable("This isn't an Attic move file.")
        }
        guard let lengthData = try handle.read(upToCount: 4), lengthData.count == 4 else {
            throw MoveError.unreadable("The file is cut short.")
        }
        let length = Int(Self.readUInt32(lengthData))
        guard length < 64 * 1024, let data = try handle.read(upToCount: length), data.count == length else {
            throw MoveError.unreadable("The file is cut short.")
        }
        let header: Header
        do { header = try Self.decoder.decode(Header.self, from: data) } catch {
            throw MoveError.unreadable("The file's header is damaged.")
        }
        guard header.format == 1 else {
            throw MoveError.refused("This file was made by a newer Attic. Upgrade Attic here first.")
        }
        return (header, data)
    }

    /// Decrypts the whole file into `folder`, checking every entry against the manifest.
    /// Throws, leaving `folder` to be thrown away, if anything is wrong or missing.
    static func extract(_ path: String, passphrase: String, into folder: String) throws -> (Header, Manifest) {
        guard let handle = FileHandle(forReadingAtPath: path) else { throw MoveError.unreadable("Couldn't open \(path).") }
        defer { try? handle.close() }
        let (header, headerData) = try Self.readHeader(from: handle)
        let key = try header.kdf.key(for: passphrase)
        if let check = header.keyCheck, check != Header.keyCheck(key) { throw MoveError.wrongPassphrase }
        let reader = ChunkOpener(handle: handle, key: key, headerDigest: Data(SHA256.hash(data: headerData)))

        let manifestHead = try Self.readEntryHead(reader)
        guard manifestHead.name == "manifest.json", manifestHead.size < 16 << 20 else {
            throw MoveError.unreadable("The file has no manifest.")
        }
        let manifest: Manifest
        do { manifest = try Self.decoder.decode(Manifest.self, from: reader.read(Int(manifestHead.size))) } catch {
            throw MoveError.unreadable("The file's manifest is damaged.")
        }
        guard manifest.format == 1 else { throw MoveError.refused("This file was made by a newer Attic. Upgrade Attic here first.") }

        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for expected in manifest.entries {
            try Entry.validate(expected.name)
            let head = try Self.readEntryHead(reader)
            guard head.name == expected.name, head.size == expected.size else {
                throw MoveError.unreadable("The file's contents don't match its manifest.")
            }
            let target = folder + "/" + expected.name
            try FileManager.default.createDirectory(
                atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
            )
            guard FileManager.default.createFile(atPath: target, contents: nil, attributes: [.posixPermissions: 0o600]),
                  let output = FileHandle(forWritingAtPath: target)
            else { throw MoveError.refused("Couldn't write \(target).") }
            var hash = SHA256()
            var left = head.size
            do {
                while left > 0 {
                    let piece = try reader.read(Int(min(left, Int64(Self.chunkSize))))
                    hash.update(data: piece)
                    try output.write(contentsOf: piece)
                    left -= Int64(piece.count)
                }
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            guard Self.hex(hash.finalize()) == expected.sha256 else {
                throw MoveError.unreadable("\(expected.name) in the file is damaged.")
            }
        }
        guard try reader.isAtEnd() else { throw MoveError.unreadable("The file has more in it than its manifest lists.") }
        return (header, manifest)
    }

    private static func readEntryHead(_ reader: ChunkOpener) throws -> (name: String, size: Int64) {
        let nameLength = Int(Self.readUInt16(try reader.read(2)))
        let name = String(decoding: try reader.read(nameLength), as: UTF8.self)
        let size = Int64(bitPattern: Self.readUInt64(try reader.read(8)))
        guard size >= 0 else { throw MoveError.unreadable("The file is damaged.") }
        return (name, size)
    }

    enum Entry {
        /// Only the names Attic writes, so nothing in a file can land outside the folder it's
        /// unpacked in.
        static func validate(_ name: String) throws {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            let allowedTop = ["identity.json", "attic.sqlite", "helpers"]
            guard !name.isEmpty, !name.hasPrefix("/"), let first = parts.first, allowedTop.contains(String(first)),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") })
            else { throw MoveError.unreadable("The file names something Attic doesn't restore: \(name)") }
        }
    }

    // MARK: Bytes

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    static func readUInt16(_ data: Data) -> UInt16 { data.reduce(0) { $0 << 8 | UInt16($1) } }
    static func readUInt32(_ data: Data) -> UInt32 { data.reduce(0) { $0 << 8 | UInt32($1) } }
    static func readUInt64(_ data: Data) -> UInt64 { data.reduce(0) { $0 << 8 | UInt64($1) } }

    static func associatedData(headerDigest: Data, index: UInt64, isFinal: Bool) -> Data {
        headerDigest + Self.bigEndian(index) + Data([isFinal ? 1 : 0])
    }
}

/// Seals a byte stream in fixed-size chunks, the last one marked as last.
private final class ChunkSealer {
    let handle: FileHandle
    let key: SymmetricKey
    let headerDigest: Data
    var buffer = Data()
    var index: UInt64 = 0

    init(handle: FileHandle, key: SymmetricKey, headerDigest: Data) {
        self.handle = handle
        self.key = key
        self.headerDigest = headerDigest
    }

    func append(_ data: Data) throws {
        self.buffer.append(data)
        while self.buffer.count > MoveBundle.chunkSize {
            // Strictly more than a chunk: the last chunk is never empty unless the stream is.
            try self.seal(Data(self.buffer.prefix(MoveBundle.chunkSize)), isFinal: false)
            self.buffer.removeFirst(MoveBundle.chunkSize)
        }
    }

    func finish() throws {
        try self.seal(self.buffer, isFinal: true)
        self.buffer = Data()
    }

    private func seal(_ plain: Data, isFinal: Bool) throws {
        let aad = MoveBundle.associatedData(headerDigest: self.headerDigest, index: self.index, isFinal: isFinal)
        let box = try AES.GCM.seal(plain, using: self.key, authenticating: aad)
        guard let combined = box.combined else { throw MoveError.refused("Encryption failed.") }
        try self.handle.write(contentsOf: MoveBundle.bigEndian(UInt32(combined.count)) + Data([isFinal ? 1 : 0]) + combined)
        self.index += 1
    }
}

/// Opens chunks in order and hands out exact byte counts across them.
private final class ChunkOpener {
    let handle: FileHandle
    let key: SymmetricKey
    let headerDigest: Data
    var buffer = Data()
    var index: UInt64 = 0
    var sawFinal = false

    init(handle: FileHandle, key: SymmetricKey, headerDigest: Data) {
        self.handle = handle
        self.key = key
        self.headerDigest = headerDigest
    }

    func read(_ count: Int) throws -> Data {
        while self.buffer.count < count {
            guard try self.next() else { throw MoveError.unreadable("The file is cut short. Copy it again.") }
        }
        let piece = Data(self.buffer.prefix(count))
        self.buffer.removeFirst(count)
        return piece
    }

    /// True once everything is read, the last chunk included, and nothing follows it.
    func isAtEnd() throws -> Bool {
        if !self.sawFinal { _ = try self.next() }
        guard self.sawFinal, self.buffer.isEmpty else { return false }
        return try self.handle.read(upToCount: 1)?.isEmpty ?? true
    }

    private func next() throws -> Bool {
        guard !self.sawFinal else { return false }
        guard let head = try self.handle.read(upToCount: 5), head.count == 5 else { return false }
        let length = Int(MoveBundle.readUInt32(head.prefix(4)))
        let isFinal = head[head.startIndex + 4] == 1
        guard length <= MoveBundle.chunkSize + 64, let sealed = try self.handle.read(upToCount: length), sealed.count == length else {
            return false
        }
        let aad = MoveBundle.associatedData(headerDigest: self.headerDigest, index: self.index, isFinal: isFinal)
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            self.buffer.append(try AES.GCM.open(box, using: self.key, authenticating: aad))
        } catch {
            throw MoveError.unreadable("The file is damaged: part \(self.index + 1) doesn't open. Copy it again.")
        }
        self.index += 1
        self.sawFinal = isFinal
        return true
    }
}

enum MoveError: Error, Equatable, CustomStringConvertible {
    case wrongPassphrase
    case unreadable(String)
    case refused(String)

    var description: String {
        switch self {
        case .wrongPassphrase: "That passphrase doesn't open this file."
        case let .unreadable(reason), let .refused(reason): reason
        }
    }
}
