import Foundation
import Vapor

/// The waveform an audio file's player draws: its loudest moments, measured once on the
/// server and cached on disk, so a browser never downloads a long recording just to draw it.
///
/// ffmpeg decodes the file to 8 kHz mono and the peaks are kept per 10 ms, then folded down
/// to at most `count` columns. The cache is keyed by the file's content, so a copy, a rename
/// or a share link all reuse it; a new version of the file gets a new entry.
enum AudioPeaks {
    struct Peaks: Codable, Equatable {
        var version = 1
        /// Seconds of audio the peaks cover.
        var duration: Double
        /// Each column's loudest sample, 0...255.
        var peaks: [UInt8]
    }

    struct Unavailable: Error, CustomStringConvertible {
        var description: String
    }

    /// The most columns kept: enough for a 1,000-point-wide player on a retina screen.
    static let count = 2000
    static let sampleRate = 8000
    static let samplesPerBlock = 80 // 10 ms
    /// A decode that takes longer than this gives up; the player then shows a plain bar.
    static let timeout: Duration = .seconds(180)

    /// The ffmpeg binary, if this machine has one: ATTIC_FFMPEG, or the usual places.
    static let ffmpeg: String? = {
        let candidates = [ProcessInfo.processInfo.environment["ATTIC_FFMPEG"]].compactMap(\.self)
            + ["/usr/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    static func cacheKey(_ item: ItemRecord) throws -> String {
        if let hash = item.contentHash, !hash.isEmpty, hash.allSatisfy(\.isHexDigit) { return "v1-\(hash.lowercased())" }
        return try "v1-\(item.requireID().uuidString.lowercased())-\(item.contentVersion)-\(item.size)"
    }

    /// The JSON response for an audio file, from the cache or a fresh decode.
    static func response(for item: ItemRecord, req: Request) async throws -> Response {
        guard item.kind == .file, FileType.of(item.name) == .audio else { throw Abort(.notFound) }
        let key = try self.cacheKey(item)
        let folder = req.application.attic.systemPath + "/cache/peaks"
        let path = "\(folder)/\(key).json"
        let etag = "\"\(key)\""
        if req.headers.first(name: .ifNoneMatch) == etag { return Response(status: .notModified) }

        let data: Data
        if let cached = FileManager.default.contents(atPath: path) {
            data = cached
        } else {
            guard let ffmpeg = self.ffmpeg else { throw Abort(.notFound, reason: "Waveforms need ffmpeg on the server.") }
            let source = try await req.store.path(of: item)
            let peaks: Peaks
            do {
                peaks = try await Inflight.shared.run(key) { try await self.decode(source, ffmpeg: ffmpeg) }
            } catch {
                req.logger.notice("No waveform for \(item.name): \(error)")
                throw Abort(.notFound, reason: "This file’s sound couldn’t be read.")
            }
            data = try JSONEncoder().encode(peaks)
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let temporary = "\(path).\(UUID().uuidString).tmp"
            if FileManager.default.createFile(atPath: temporary, contents: data) {
                _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: temporary))
                try? FileManager.default.removeItem(atPath: temporary)
            }
        }
        var headers = HTTPHeaders()
        headers.contentType = .json
        headers.replaceOrAdd(name: .cacheControl, value: "private, max-age=86400")
        headers.replaceOrAdd(name: .eTag, value: etag)
        return Response(status: .ok, headers: headers, body: .init(data: data))
    }

    /// Runs ffmpeg and folds its samples into peaks as they stream out.
    static func decode(_ path: String, ffmpeg: String) async throws -> Peaks {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-nostdin", "-v", "error", "-i", path, "-map", "0:a:0", "-vn",
            "-ac", "1", "-ar", String(self.sampleRate), "-f", "s16le", "-",
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()

        let timeout = Task {
            try await Task.sleep(for: self.timeout)
            if process.isRunning { process.terminate() }
        }
        defer { timeout.cancel() }

        let blocks: [UInt8] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Reading blocks, so it gets a thread of its own rather than a Swift concurrency one.
                Thread.detachNewThread {
                    let reader = pipe.fileHandleForReading
                    var folder = BlockFolder()
                    while let chunk = try? reader.read(upToCount: 64 * 1024), !chunk.isEmpty {
                        folder.add(chunk)
                    }
                    process.waitUntilExit()
                    if process.terminationStatus == 0, !folder.blocks.isEmpty {
                        continuation.resume(returning: folder.finish())
                    } else {
                        continuation.resume(throwing: Unavailable(description: "ffmpeg exited with \(process.terminationStatus)"))
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        let duration = Double(blocks.count * self.samplesPerBlock) / Double(self.sampleRate)
        return Peaks(duration: duration, peaks: self.fold(blocks, into: self.count))
    }

    /// Each column takes the loudest of the blocks it covers.
    static func fold(_ blocks: [UInt8], into count: Int) -> [UInt8] {
        guard blocks.count > count, count > 0 else { return blocks }
        return (0..<count).map { column in
            let start = column * blocks.count / count
            let end = max(start + 1, (column + 1) * blocks.count / count)
            return blocks[start..<end].max() ?? 0
        }
    }

    /// 16-bit samples in, one 0...255 peak per 10 ms block out.
    struct BlockFolder {
        var blocks: [UInt8] = []
        private var carry: UInt8?
        private var inBlock = 0
        private var loudest: Int32 = 0

        mutating func add(_ data: Data) {
            var bytes = [UInt8](data)
            if let carry { bytes.insert(carry, at: 0); self.carry = nil }
            if bytes.count % 2 == 1 { self.carry = bytes.removeLast() }
            var index = 0
            while index < bytes.count {
                let sample = Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)
                self.loudest = max(self.loudest, abs(Int32(sample)))
                self.inBlock += 1
                if self.inBlock == AudioPeaks.samplesPerBlock { self.flush() }
                index += 2
            }
        }

        private mutating func flush() {
            self.blocks.append(UInt8(min(255, (self.loudest * 255 + 16383) / 32767)))
            self.inBlock = 0
            self.loudest = 0
        }

        mutating func finish() -> [UInt8] {
            if self.inBlock > 0 { self.flush() }
            return self.blocks
        }
    }

    /// One decode per file at a time, however many players ask for it at once.
    actor Inflight {
        static let shared = Inflight()
        private var running: [String: Task<Peaks, any Error>] = [:]

        func run(_ key: String, _ work: @escaping @Sendable () async throws -> Peaks) async throws -> Peaks {
            if let task = self.running[key] { return try await task.value }
            let task = Task { try await work() }
            self.running[key] = task
            defer { self.running[key] = nil }
            return try await task.value
        }
    }
}
