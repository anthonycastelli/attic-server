import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

@Suite(.serialized)
struct PreviewTests {
    let web = WebTests()

    @Test func theFilePageShowsTextAndItsDetails() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let notes = try await client.upload(Data("# Packing\n- Sunscreen <b>\n- Kayaks\n".utf8), name: "Trip Notes.md")
            let cookie = try await self.web.signIn(app)
            let page = try await FilesWebTests.json(app, "web/browse/\(notes.id.uuidString)", cookie: cookie)
            #expect(page.status == .ok)
            #expect(page.object["kind"] as? String == "file")
            let preview = try await FilesWebTests.preview(app, notes.id, cookie: cookie)
            #expect(preview["kind"] as? String == "markdown")
            #expect((preview["text"] as? String)?.contains("Sunscreen <b>") == true)
            #expect((preview["html"] as? String)?.contains("&lt;b&gt;") == true)
            let details = preview["details"] as? [[String: Any]] ?? []
            #expect(details.contains { $0["label"] as? String == "Lines" && $0["value"] as? String == "4" })
            #expect(details.contains { $0["value"] as? String == "Markdown document" })
            #expect(preview["downloadHref"] as? String == "/download/\(notes.id.uuidString)")
        }
    }

    @Test func filesWithNoPreviewGetThePlaceholder() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            var zip = Data([0x50, 0x4B, 0x03, 0x04]); zip.append(Data(repeating: 0, count: 64))
            let archive = try await client.upload(zip, name: "Recipes.zip")
            let binary = try await client.upload(Data([0x00, 0x01, 0xFF, 0x00]), name: "firmware.bin")
            let unknownText = try await client.upload(Data("plain words".utf8), name: "README")
            let cookie = try await self.web.signIn(app)
            for item in [archive, binary] {
                let preview = try await FilesWebTests.preview(app, item.id, cookie: cookie)
                #expect(preview["kind"] as? String == "none")
                #expect(preview["inlineHref"] == nil)
            }
            let preview = try await FilesWebTests.preview(app, unknownText.id, cookie: cookie)
            #expect(preview["kind"] as? String == "text")
            #expect(preview["text"] as? String == "plain words")
        }
    }

    @Test func mediaGetsThePlayerAndIsServedInline() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let video = try await client.upload(Data(repeating: 7, count: 4096), name: "Drone.mp4")
            let song = try await client.upload(Data(repeating: 3, count: 512), name: "Banjo.m4a")
            let pdf = try await client.upload(Data("%PDF-1.4".utf8), name: "Itinerary.pdf")
            let cookie = try await self.web.signIn(app)
            let moving = try await FilesWebTests.preview(app, video.id, cookie: cookie)
            #expect(moving["kind"] as? String == "video")
            #expect(moving["inlineHref"] as? String == "/view/\(video.id.uuidString)?v=\(video.contentVersion)")
            #expect((moving["details"] as? [[String: Any]])?.contains { $0["probe"] as? String == "duration" } == true)
            let audio = try await FilesWebTests.preview(app, song.id, cookie: cookie)
            #expect(audio["kind"] as? String == "audio")
            #expect(audio["peaksHref"] as? String == "/peaks/\(song.id.uuidString)?v=\(song.contentVersion)")
            #expect(audio["bytes"] as? Int == 512)
            var range = self.web.cookieHeaders(cookie)
            range.add(name: .range, value: "bytes=0-99")
            try await app.testing().test(.GET, "view/\(video.id.uuidString)", headers: range) { res in
                #expect(res.status == .partialContent)
                #expect(res.body.readableBytes == 100)
                #expect(res.headers.first(name: .contentDisposition)?.hasPrefix("inline") == true)
                #expect(res.headers.first(name: "Content-Security-Policy")?.hasPrefix("sandbox") == true)
            }
            // A PDF can't be sandboxed or the browser won't draw it, but it still runs nothing.
            try await app.testing().test(.GET, "view/\(pdf.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                let policy = res.headers.first(name: "Content-Security-Policy") ?? ""
                #expect(!policy.contains("sandbox"))
                #expect(policy.contains("default-src 'none'"))
                #expect(policy.contains("frame-ancestors 'self'"))
            }
            // Signed out, the file stays private.
            try await app.testing().test(.GET, "view/\(video.id.uuidString)") { res in
                #expect(res.status != .ok && res.status != .partialContent)
            }
        }
    }

    @Test func aViewOnlyLinkPreviewsButNeverOffersTheDownload() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let notes = try await client.upload(Data("hello from the lake".utf8), name: "notes.txt")
            var request = ShareTests.publicLink
            request.allowDownload = false
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(notes.id), body: request, expect: .created)
            let page = try await WebJSON.link(app, link.token)
            let preview = page["preview"] as? [String: Any]
            #expect(preview?["text"] as? String == "hello from the lake")
            #expect(preview?["downloadHref"] == nil)
            #expect(page["access"] as? String == "View only")
            #expect(!page.body.contains("/download"))
        }
    }
}
