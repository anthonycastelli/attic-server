import Foundation
import NIOCore
import Vapor

/// A folder as one zip, written while it's read: files are stored, not compressed (photos
/// and videos don't shrink), and every size is known first, so the response has a length
/// and browsers show progress. Past 4 GB or 65,535 entries it switches to ZIP64.
struct ZipStream: Sendable {
    struct Entry: Sendable {
        /// Inside the archive. A folder's ends in `/`.
        var path: String
        /// On disk; `nil` for a folder.
        var file: String?
        var size: Int64
        var modified: Date

        var isFolder: Bool { self.file == nil }
    }

    let entries: [Entry]
    let zip64: Bool

    /// `zip64` forces the choice, for tests.
    init(entries: [Entry], zip64: Bool? = nil) {
        self.entries = entries
        let data = entries.reduce(Int64(0)) { $0 + $1.size }
        let headers = entries.reduce(Int64(0)) { $0 + Int64(200 + 2 * $1.path.utf8.count) }
        self.zip64 = zip64 ?? (entries.count >= 0xFFFF || data + headers >= 0xFFFF_FFFF)
    }

    // MARK: Sizes

    private func localHeaderLength(_ entry: Entry) -> Int64 {
        30 + Int64(entry.path.utf8.count) + (self.zip64 && !entry.isFolder ? 20 : 0)
    }

    private func descriptorLength(_ entry: Entry) -> Int64 {
        entry.isFolder ? 0 : (self.zip64 ? 24 : 16)
    }

    private func centralLength(_ entry: Entry) -> Int64 {
        46 + Int64(entry.path.utf8.count) + (self.zip64 ? (entry.isFolder ? 12 : 28) : 0)
    }

    /// Exactly how many bytes `write` produces.
    var length: Int64 {
        var total: Int64 = 0
        for entry in self.entries {
            total += self.localHeaderLength(entry) + entry.size + self.descriptorLength(entry) + self.centralLength(entry)
        }
        return total + (self.zip64 ? 56 + 20 : 0) + 22
    }

    // MARK: Writing

    /// Streams the archive. A file that's shorter on disk than the index says is padded with
    /// zeros, and a longer one cut, so the archive stays the length promised.
    func write(to writer: any AsyncBodyStreamWriter, fileio: FileIO, logger: Logger) async throws {
        var offsets: [Int64] = []
        var crcs: [UInt32] = []
        var offset: Int64 = 0

        for entry in self.entries {
            offsets.append(offset)
            var header = ByteBuffer()
            self.writeLocalHeader(entry, to: &header)
            offset += Int64(header.readableBytes)
            try await writer.write(.buffer(header))

            guard let file = entry.file else {
                crcs.append(0)
                continue
            }
            var crc = CRC32()
            var remaining = entry.size
            do {
                for try await var chunk in try await fileio.readFile(at: file, chunkSize: 256 << 10) {
                    guard remaining > 0 else { break }
                    if Int64(chunk.readableBytes) > remaining {
                        chunk = chunk.getSlice(at: chunk.readerIndex, length: Int(remaining)) ?? chunk
                    }
                    crc.update(chunk)
                    remaining -= Int64(chunk.readableBytes)
                    try await writer.write(.buffer(chunk))
                }
            } catch {
                logger.warning("Zip: couldn't read \(entry.path): \(error)")
            }
            while remaining > 0 {
                let count = Int(min(remaining, 256 << 10))
                var zeros = ByteBuffer()
                zeros.writeRepeatingByte(0, count: count)
                crc.update(zeros)
                remaining -= Int64(count)
                try await writer.write(.buffer(zeros))
            }
            offset += entry.size
            crcs.append(crc.value)

            var descriptor = ByteBuffer()
            descriptor.writeInteger(UInt32(0x0807_4B50), endianness: .little)
            descriptor.writeInteger(crc.value, endianness: .little)
            if self.zip64 {
                descriptor.writeInteger(UInt64(entry.size), endianness: .little)
                descriptor.writeInteger(UInt64(entry.size), endianness: .little)
            } else {
                descriptor.writeInteger(UInt32(entry.size), endianness: .little)
                descriptor.writeInteger(UInt32(entry.size), endianness: .little)
            }
            offset += Int64(descriptor.readableBytes)
            try await writer.write(.buffer(descriptor))
        }

        var central = ByteBuffer()
        let centralStart = offset
        for (index, entry) in self.entries.enumerated() {
            self.writeCentralHeader(entry, crc: crcs[index], offset: offsets[index], to: &central)
        }
        let centralSize = Int64(central.readableBytes)
        let count = Int64(self.entries.count)
        if self.zip64 {
            let recordStart = centralStart + centralSize
            central.writeInteger(UInt32(0x0606_4B50), endianness: .little)
            central.writeInteger(UInt64(44), endianness: .little)
            central.writeInteger(UInt16(0x032D), endianness: .little)
            central.writeInteger(UInt16(45), endianness: .little)
            central.writeInteger(UInt32(0), endianness: .little)
            central.writeInteger(UInt32(0), endianness: .little)
            central.writeInteger(UInt64(count), endianness: .little)
            central.writeInteger(UInt64(count), endianness: .little)
            central.writeInteger(UInt64(centralSize), endianness: .little)
            central.writeInteger(UInt64(centralStart), endianness: .little)
            central.writeInteger(UInt32(0x0706_4B50), endianness: .little)
            central.writeInteger(UInt32(0), endianness: .little)
            central.writeInteger(UInt64(recordStart), endianness: .little)
            central.writeInteger(UInt32(1), endianness: .little)
        }
        central.writeInteger(UInt32(0x0605_4B50), endianness: .little)
        central.writeInteger(UInt16(0), endianness: .little)
        central.writeInteger(UInt16(0), endianness: .little)
        central.writeInteger(self.zip64 ? UInt16.max : UInt16(count), endianness: .little)
        central.writeInteger(self.zip64 ? UInt16.max : UInt16(count), endianness: .little)
        central.writeInteger(self.zip64 ? UInt32.max : UInt32(centralSize), endianness: .little)
        central.writeInteger(self.zip64 ? UInt32.max : UInt32(centralStart), endianness: .little)
        central.writeInteger(UInt16(0), endianness: .little)
        try await writer.write(.buffer(central))
    }

    /// The size and CRC come after the data, in a descriptor; the sizes are here too, which
    /// readers that stream (rather than read the directory at the end) need for stored files.
    private func writeLocalHeader(_ entry: Entry, to buffer: inout ByteBuffer) {
        let (time, date) = Self.dosTime(entry.modified)
        let name = Array(entry.path.utf8)
        let wide = self.zip64 && !entry.isFolder
        buffer.writeInteger(UInt32(0x0403_4B50), endianness: .little)
        buffer.writeInteger(UInt16(self.zip64 ? 45 : 20), endianness: .little)
        buffer.writeInteger(UInt16(entry.isFolder ? 0x0800 : 0x0808), endianness: .little)
        buffer.writeInteger(UInt16(0), endianness: .little)
        buffer.writeInteger(time, endianness: .little)
        buffer.writeInteger(date, endianness: .little)
        buffer.writeInteger(UInt32(0), endianness: .little)
        buffer.writeInteger(wide ? UInt32.max : UInt32(entry.size), endianness: .little)
        buffer.writeInteger(wide ? UInt32.max : UInt32(entry.size), endianness: .little)
        buffer.writeInteger(UInt16(name.count), endianness: .little)
        buffer.writeInteger(UInt16(wide ? 20 : 0), endianness: .little)
        buffer.writeBytes(name)
        if wide {
            buffer.writeInteger(UInt16(0x0001), endianness: .little)
            buffer.writeInteger(UInt16(16), endianness: .little)
            buffer.writeInteger(UInt64(entry.size), endianness: .little)
            buffer.writeInteger(UInt64(entry.size), endianness: .little)
        }
    }

    private func writeCentralHeader(_ entry: Entry, crc: UInt32, offset: Int64, to buffer: inout ByteBuffer) {
        let (time, date) = Self.dosTime(entry.modified)
        let name = Array(entry.path.utf8)
        let wideSizes = self.zip64 && !entry.isFolder
        buffer.writeInteger(UInt32(0x0201_4B50), endianness: .little)
        buffer.writeInteger(UInt16(0x0300 | (self.zip64 ? 45 : 20)), endianness: .little)
        buffer.writeInteger(UInt16(self.zip64 ? 45 : 20), endianness: .little)
        buffer.writeInteger(UInt16(entry.isFolder ? 0x0800 : 0x0808), endianness: .little)
        buffer.writeInteger(UInt16(0), endianness: .little)
        buffer.writeInteger(time, endianness: .little)
        buffer.writeInteger(date, endianness: .little)
        buffer.writeInteger(crc, endianness: .little)
        buffer.writeInteger(wideSizes ? UInt32.max : UInt32(entry.size), endianness: .little)
        buffer.writeInteger(wideSizes ? UInt32.max : UInt32(entry.size), endianness: .little)
        buffer.writeInteger(UInt16(name.count), endianness: .little)
        buffer.writeInteger(UInt16(self.zip64 ? (entry.isFolder ? 12 : 28) : 0), endianness: .little)
        buffer.writeInteger(UInt16(0), endianness: .little)
        buffer.writeInteger(UInt16(0), endianness: .little)
        buffer.writeInteger(UInt16(0), endianness: .little)
        let mode: UInt32 = entry.isFolder ? 0o040755 : 0o100644
        buffer.writeInteger(mode << 16 | (entry.isFolder ? 0x10 : 0), endianness: .little)
        buffer.writeInteger(self.zip64 ? UInt32.max : UInt32(offset), endianness: .little)
        buffer.writeBytes(name)
        if self.zip64 {
            buffer.writeInteger(UInt16(0x0001), endianness: .little)
            buffer.writeInteger(UInt16(entry.isFolder ? 8 : 24), endianness: .little)
            if !entry.isFolder {
                buffer.writeInteger(UInt64(entry.size), endianness: .little)
                buffer.writeInteger(UInt64(entry.size), endianness: .little)
            }
            buffer.writeInteger(UInt64(offset), endianness: .little)
        }
    }

    /// MS-DOS time and date, in the server's own time zone, as zips have always had them.
    static func dosTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year: Int = min(max((parts.year ?? 1980) - 1980, 0), 127)
        let hour: Int = parts.hour ?? 0
        let minute: Int = parts.minute ?? 0
        let second: Int = parts.second ?? 0
        let month: Int = parts.month ?? 1
        let dayOfMonth: Int = parts.day ?? 1
        var time: Int = hour << 11
        time |= minute << 5
        time |= second / 2
        var day: Int = year << 9
        day |= month << 5
        day |= dayOfMonth
        return (UInt16(time), UInt16(day))
    }
}

/// The zip checksum (IEEE CRC-32).
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var value: UInt32 { self.state ^ 0xFFFF_FFFF }

    mutating func update(_ buffer: ByteBuffer) {
        buffer.withUnsafeReadableBytes { self.update($0) }
    }

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        var state = self.state
        Self.table.withUnsafeBufferPointer { table in
            for byte in bytes {
                state = table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8)
            }
        }
        self.state = state
    }
}
