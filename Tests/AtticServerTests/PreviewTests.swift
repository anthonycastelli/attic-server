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
            try await app.testing().test(.GET, "item/\(notes.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                let body = res.body.string
                #expect(res.status == .ok)
                #expect(body.contains("stage-markdown"))
                #expect(body.contains("Sunscreen &lt;b&gt;"))
                #expect(body.contains("<dt>Lines</dt><dd >4</dd>") || body.contains("<dt>Lines</dt><dd>4</dd>"))
                #expect(body.contains("Markdown document"))
                #expect(body.contains("href=\"/download/\(notes.id.uuidString)\""))
            }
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
                try await app.testing().test(.GET, "item/\(item.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                    #expect(res.body.string.contains("stage-none"))
                    #expect(res.body.string.contains("can’t be shown in the browser"))
                    #expect(!res.body.string.contains("data-placeholder hidden"))
                }
            }
            try await app.testing().test(.GET, "item/\(unknownText.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("stage-text"))
                #expect(res.body.string.contains("plain words"))
            }
        }
    }

    @Test func mediaGetsThePlayerAndIsServedInline() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let video = try await client.upload(Data(repeating: 7, count: 4096), name: "Drone.mp4")
            let song = try await client.upload(Data(repeating: 3, count: 512), name: "Banjo.m4a")
            let pdf = try await client.upload(Data("%PDF-1.4".utf8), name: "Itinerary.pdf")
            let cookie = try await self.web.signIn(app)
            try await app.testing().test(.GET, "item/\(video.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("data-player=\"video\""))
                #expect(res.body.string.contains("src=\"/view/\(video.id.uuidString)\""))
                #expect(res.body.string.contains("data-probe=\"duration\""))
            }
            try await app.testing().test(.GET, "item/\(song.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.body.string.contains("data-player=\"audio\""))
            }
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
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(res.body.string.contains("hello from the lake"))
                #expect(res.body.string.contains("View only"))
                #expect(!res.body.string.contains("/download"))
            }
        }
    }
}
