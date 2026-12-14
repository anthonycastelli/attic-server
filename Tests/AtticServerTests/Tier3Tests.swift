import AtticAPI
@testable import AtticServer
import Foundation
import NIOCore
import Testing
import VaporTesting

struct GalleryLinkTests {
    @Test func crcMatchesTheStandard() {
        var crc = CRC32()
        crc.update(ByteBuffer(string: "123456789"))
        #expect(crc.value == 0xCBF4_3926)
    }

    /// Collects what a stream writes.
    final class Collector: AsyncBodyStreamWriter, @unchecked Sendable {
        var data = Data()
        func write(_ result: BodyStreamResult) async throws {
            if case let .buffer(buffer) = result { self.data.append(contentsOf: buffer.readableBytesView) }
        }
    }

    @Test(arguments: [false, true]) func zipsAreTheLengthPromisedAndOpen(zip64: Bool) async throws {
        try await withTestApp { app in
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try Data("hello".utf8).write(to: dir.appending(path: "a.txt"))
            try Data(repeating: 9, count: 70_000).write(to: dir.appending(path: "b.bin"))
            let entries = [
                ZipStream.Entry(path: "Top/", file: nil, size: 0, modified: Date()),
                ZipStream.Entry(path: "Top/a.txt", file: dir.appending(path: "a.txt").path, size: 5, modified: Date()),
                ZipStream.Entry(path: "Top/b.bin", file: dir.appending(path: "b.bin").path, size: 70_000, modified: Date()),
                // Gone from disk: padded, so the archive still opens.
                ZipStream.Entry(path: "Top/gone.txt", file: dir.appending(path: "gone.txt").path, size: 3, modified: Date()),
            ]
            let zip = ZipStream(entries: entries, zip64: zip64)
            let collector = Collector()
            let req = Request(application: app, on: app.eventLoopGroup.next())
            try await zip.write(to: collector, fileio: req.fileio, logger: app.logger)
            #expect(Int64(collector.data.count) == zip.length)
            guard FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip") else { return }
            let file = dir.appending(path: "out.zip")
            try collector.data.write(to: file)
            let unzip = Process()
            unzip.executableURL = URL(filePath: "/usr/bin/unzip")
            unzip.arguments = ["-t", file.path]
            unzip.standardOutput = Pipe()
            try unzip.run()
            unzip.waitUntilExit()
            #expect(unzip.terminationStatus == 0)
        }
    }

    @Test func aFolderLinkDownloadsAsOneZip() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Lake House")
            let inner = try await client.folder("Day 2", in: folder.id)
            try await client.upload(Data("dock at dawn".utf8), name: "dock.jpg", in: folder.id)
            try await client.upload(Data(repeating: 7, count: 300_000), name: "boat.mov", in: inner.id)
            _ = try await client.folder("Empty", in: folder.id)
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(folder.id), body: ShareTests.publicLink, expect: .created)

            var zip = Data()
            try await app.testing(method: .running(port: 0)).test(.GET, "files/\(link.token)/zip") { res in
                #expect(res.status == .ok)
                #expect(res.headers.contentType?.description == "application/zip")
                #expect(res.headers.first(name: .contentDisposition)?.contains("Lake House.zip") == true)
                zip = Data(res.body.readableBytesView)
                #expect(res.headers.first(name: .contentLength) == String(zip.count))
            }
            // The end record counts the top folder, Day 2, Empty and the two files.
            let end = try #require(zip.lastRange(of: Data([0x50, 0x4B, 0x05, 0x06])))
            #expect(Int(zip[end.lowerBound + 10]) == 5)

            if FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip") {
                let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).zip")
                try zip.write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                let unzip = Process()
                unzip.executableURL = URL(filePath: "/usr/bin/unzip")
                unzip.arguments = ["-t", file.path]
                let out = Pipe()
                unzip.standardOutput = out
                try unzip.run()
                unzip.waitUntilExit()
                let report = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                #expect(unzip.terminationStatus == 0, "\(report)")
                #expect(report.contains("Lake House/Day 2/boat.mov"))
            }

            let links: [ShareLinkDTO] = try await client.send(.GET, Endpoint.links)
            #expect(links.first { $0.id == link.id }?.downloadCount == 1)
        }
    }

    @Test func aFolderOfPhotosOpensAsAGallery() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Summer")
            for name in ["a.jpg", "b.heic", "c.mov", "notes.txt"] {
                try await client.upload(Data(name.utf8), name: name, in: folder.id)
            }
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(folder.id), body: ShareTests.publicLink, expect: .created)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("class=\"gallery\""))
                #expect(res.body.string.contains("/files/\(link.token)/zip"))
            }
            let viewOnly = CreateShareLinkRequest(kind: .public, password: nil, expiresInDays: nil, requireSignIn: false, allowDownload: false)
            let other = try await client.folder("Docs")
            let docs: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(other.id), body: viewOnly, expect: .created)
            try await client.upload(Data("x".utf8), name: "x.txt", in: other.id)
            try await app.testing().test(.GET, "files/\(docs.token)") { res in
                #expect(!res.body.string.contains("class=\"gallery\""))
                #expect(!res.body.string.contains("/zip"))
            }
            try await app.testing().test(.GET, "files/\(docs.token)/zip") { res in
                #expect(res.status == .forbidden)
            }
        }
    }
}

struct SpaceReportTests {
    @Test func theIndexListsEverythingAPageAtATime() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Photos")
            for index in 0..<5 {
                try await client.upload(Data("\(index)".utf8), name: "\(index).jpg", in: folder.id)
            }
            var seen: [ItemDTO] = []
            var cursor: String?
            repeat {
                var path = Endpoint.itemIndex + "?limit=2"
                if let cursor { path += "&cursor=\(cursor)" }
                let page: ChildrenPage = try await client.send(.GET, path)
                seen += page.items
                cursor = page.nextCursor
            } while cursor != nil
            #expect(Set(seen.map(\.id)).count == seen.count)
            #expect(seen.contains { $0.id == folder.id })
            #expect(seen.filter { $0.parentID == folder.id }.count == 5)
            #expect(!seen.contains { $0.parentID == nil })
        }
    }

    @Test func theReportFindsDuplicatesAndBigFiles() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Backups")
            let video = Data(repeating: 1, count: 50_000)
            try await client.upload(video, name: "trip.mov")
            try await client.upload(video, name: "trip copy.mov", in: folder.id)
            try await client.upload(Data(repeating: 2, count: 1000), name: "notes.pdf")
            let trashed = try await client.upload(Data(repeating: 3, count: 700), name: "old.zip")
            #expect(try await client.status(.DELETE, Endpoint.item(trashed.id)) == .noContent)

            let report: SpaceReport = try await client.send(.GET, Endpoint.myStorage)
            #expect(report.categories.first?.kind == .videos)
            #expect(report.categories.first?.bytes == 100_000)
            #expect(report.largest.first?.item.size == 50_000)
            #expect(report.trashBytes == 700)
            let group = try #require(report.duplicates.first)
            #expect(group.files.map(\.item.name) == ["trip.mov", "trip copy.mov"])
            #expect(group.files.last?.folder == "Backups")
            #expect(report.duplicateBytes == 50_000)
            #expect(report.oldVideos.isEmpty)
        }
    }
}
