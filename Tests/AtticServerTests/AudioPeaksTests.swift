import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite(.serialized)
struct AudioPeaksTests {
    let web = WebTests()

    /// Half a second of silence, then half a second of a loud 440 Hz tone, as a 16-bit WAV.
    static func wav(rate: Int = 8000) -> Data {
        var samples = [Int16](repeating: 0, count: rate / 2)
        samples += (0..<(rate / 2)).map { Int16(30000 * sin(2 * Double.pi * 440 * Double($0) / Double(rate))) }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + samples.count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(samples.count * 2))
        samples.forEach { append($0) }
        return data
    }

    @Test func foldingKeepsTheLoudestBlockInEachColumn() {
        #expect(AudioPeaks.fold([1, 9, 2, 3, 8, 4], into: 3) == [9, 3, 8])
        #expect(AudioPeaks.fold([5, 6], into: 10) == [5, 6])

        var folder = AudioPeaks.BlockFolder()
        // A loud sample split across two chunks still counts.
        let loud = Int16.max.littleEndian
        let bytes = withUnsafeBytes(of: loud) { Array($0) }
        folder.add(Data([bytes[0]]))
        folder.add(Data([bytes[1]] + [UInt8](repeating: 0, count: 158)))
        #expect(folder.finish() == [255])
    }

    @Test(.enabled(if: AudioPeaks.ffmpeg != nil, "needs ffmpeg"))
    func theSignedInPlayerGetsPeaksAndTheyAreCached() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let song = try await client.upload(Self.wav(), name: "Tone.wav")
            let notes = try await client.upload(Data("not audio".utf8), name: "notes.txt")
            let cookie = try await self.web.signIn(app)
            var etag = ""
            try await app.testing().test(.GET, "peaks/\(song.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.status == .ok)
                etag = res.headers.first(name: .eTag) ?? ""
                let peaks = try JSONDecoder().decode(AudioPeaks.Peaks.self, from: Data(buffer: res.body))
                #expect(abs(peaks.duration - 1) < 0.05)
                #expect(peaks.peaks.count == 100)
                #expect(peaks.peaks.prefix(45).allSatisfy { $0 < 5 })
                #expect(peaks.peaks.suffix(45).allSatisfy { $0 > 200 })
            }
            let cache = app.attic.systemPath + "/cache/peaks"
            #expect(try FileManager.default.contentsOfDirectory(atPath: cache).filter { $0.hasSuffix(".json") }.count == 1)
            var again = self.web.cookieHeaders(cookie)
            again.add(name: .ifNoneMatch, value: etag)
            try await app.testing().test(.GET, "peaks/\(song.id.uuidString)", headers: again) { res in
                #expect(res.status == .notModified)
            }
            try await app.testing().test(.GET, "peaks/\(notes.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.status == .notFound)
            }
            // Signed out, nothing about the file is shown.
            try await app.testing().test(.GET, "peaks/\(song.id.uuidString)") { res in
                #expect(res.status != .ok)
            }
        }
    }

    @Test(.enabled(if: AudioPeaks.ffmpeg != nil, "needs ffmpeg"))
    func aShareLinkGetsPeaksEvenWhenViewOnly() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let song = try await client.upload(Self.wav(), name: "Tone.wav")
            let other = try await client.upload(Self.wav(), name: "Private.wav")
            var request = ShareTests.publicLink
            request.allowDownload = false
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(song.id), body: request, expect: .created)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(res.body.string.contains("data-peaks=\"/files/\(link.token)/peaks/\(song.id.uuidString)\""))
            }
            try await app.testing().test(.GET, "files/\(link.token)/peaks/\(song.id.uuidString)") { res in
                #expect(res.status == .ok)
                let peaks = try JSONDecoder().decode(AudioPeaks.Peaks.self, from: Data(buffer: res.body))
                #expect(peaks.peaks.count == 100)
            }
            // A file outside the link, or a made-up link, gets nothing.
            try await app.testing().test(.GET, "files/\(link.token)/peaks/\(other.id.uuidString)") { res in
                #expect(res.status == .notFound)
            }
            try await app.testing().test(.GET, "files/not-a-real-token/peaks/\(song.id.uuidString)") { res in
                #expect(res.status != .ok)
            }
        }
    }
}
