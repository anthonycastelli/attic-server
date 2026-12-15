import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import VaporTesting

/// Open Graph tags on share pages and the preview pictures they point at.
@Suite struct LinkPreviewTests {
    static let home = "http://intersect.local:8080"

    /// A test server whose links are handed out on the home address, with or without the
    /// drawing tools.
    func withLinkApp(tools: PreviewTools = .none, _ body: (Application, TestClient) async throws -> Void) async throws {
        try await withTestApp { app in
            _ = try await app.settings.update { $0.lanURL = Self.home }
            app.previewImages = PreviewImages(
                folder: app.attic.systemPath + "/previews",
                resources: ResourcePaths.directory(app),
                tools: tools,
            )
            try await body(app, TestClient.owner(app))
        }
    }

    func link(_ client: TestClient, _ id: UUID, password: String? = nil, signIn: Bool = false, download: Bool = true) async throws -> ShareLinkDTO {
        let request = CreateShareLinkRequest(
            kind: password == nil && !signIn ? .public : .private,
            password: password, expiresInDays: nil, requireSignIn: signIn, allowDownload: download,
        )
        return try await client.send(.POST, Endpoint.itemLinks(id), body: request, expect: .created)
    }

    func meta(_ html: String, _ property: String) -> String? {
        for attribute in ["property", "name"] {
            let marker = "<meta \(attribute)=\"\(property)\" content=\""
            if let start = html.range(of: marker), let end = html[start.upperBound...].firstIndex(of: "\"") {
                return String(html[start.upperBound..<end])
            }
        }
        return nil
    }

    func bundledCard(_ app: Application) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: ResourcePaths.directory(app) + "Public/link-card.jpg"))
    }

    // MARK: Tags

    @Test func aPublicLinkDescribesTheFile() async throws {
        try await self.withLinkApp { app, client in
            let file = try await client.upload(Data(count: 4_000_000), name: "CHICKEN.wav")
            let link = try await self.link(client, file.id)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                let html = res.body.string
                #expect(self.meta(html, "og:title") == "CHICKEN.wav")
                #expect(self.meta(html, "og:description") == "WAV audio · 4 MB")
                #expect(self.meta(html, "og:type") == "website")
                #expect(self.meta(html, "og:site_name") == "Attic")
                #expect(self.meta(html, "og:url") == "\(Self.home)/files/\(link.token)")
                #expect(self.meta(html, "og:image") == "\(Self.home)/files/\(link.token)/preview.jpg")
                #expect(self.meta(html, "og:image:width") == "1200")
                #expect(self.meta(html, "og:image:height") == "630")
                #expect(self.meta(html, "twitter:card") == "summary_large_image")
                #expect(self.meta(html, "referrer") == "no-referrer")
            }
        }
    }

    @Test func somethingInsideASharedFolderGetsItsOwnPicture() async throws {
        try await self.withLinkApp { app, client in
            let folder = try await client.folder("Lake House")
            let photo = try await client.upload(Data("jpeg".utf8), name: "Sunset.jpg", in: folder.id)
            _ = try await client.upload(Data("x".utf8), name: "notes.txt", in: folder.id)
            let link = try await self.link(client, folder.id)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(self.meta(res.body.string, "og:title") == "Lake House")
                #expect(self.meta(res.body.string, "og:description") == "Folder · 2 items")
            }
            try await app.testing().test(.GET, "files/\(link.token)/i/\(photo.id.uuidString)") { res in
                #expect(self.meta(res.body.string, "og:title") == "Sunset.jpg")
                #expect(self.meta(res.body.string, "og:image") == "\(Self.home)/files/\(link.token)/i/\(photo.id.uuidString)/preview.jpg")
            }
            try await app.testing().test(.GET, "files/\(link.token)/i/\(photo.id.uuidString)/preview.jpg") { res in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .jpeg)
            }
        }
    }

    @Test func namesAreEscapedInTheTags() async throws {
        try await self.withLinkApp { app, client in
            let file = try await client.upload(Data("x".utf8), name: "\"><script>alert(1)<,script>.txt")
            let link = try await self.link(client, file.id)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(!res.body.string.contains("<script>alert"))
                #expect(self.meta(res.body.string, "og:title")?.contains("&quot;&gt;&lt;script&gt;") == true)
            }
        }
    }

    @Test func tagsUseTheRequestAddressWhenNoneIsSetUp() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            _ = try await app.settings.update { $0.lanURL = nil; $0.remoteURL = nil }
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let link = try await self.link(client, file.id)
            try await app.testing().test(.GET, "files/\(link.token)", headers: ["Host": "nas.local:8080"]) { res in
                #expect(self.meta(res.body.string, "og:image") == "http://nas.local:8080/files/\(link.token)/preview.jpg")
            }
        }
    }

    // MARK: Private links

    @Test func aPasswordLinkShowsOnlyTheGenericCard() async throws {
        try await self.withLinkApp { app, client in
            let card = try self.bundledCard(app)
            let file = try await client.upload(Data("plans".utf8), name: "Secret Plans.pdf")
            let link = try await self.link(client, file.id, password: "boathouse")
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                let html = res.body.string
                #expect(!html.contains("Secret Plans"))
                #expect(self.meta(html, "og:title") == "A private link – shared from Attic")
                #expect(self.meta(html, "og:image") == "\(Self.home)/files/\(link.token)/preview.jpg")
            }
            try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                #expect(res.status == .ok)
                #expect(Data(buffer: res.body) == card)
            }
            // Even asking for the item by its ID gets the card.
            try await app.testing().test(.GET, "files/\(link.token)/i/\(file.id.uuidString)/preview.jpg") { res in
                #expect(Data(buffer: res.body) == card)
            }
        }
    }

    @Test func aSignInLinkShowsTheGenericCardOnTheSignInPage() async throws {
        try await self.withLinkApp { app, client in
            let card = try self.bundledCard(app)
            let file = try await client.upload(Data("x".utf8), name: "Taxes 2026.pdf")
            let link = try await self.link(client, file.id, password: "boathouse", signIn: true)
            // The link's own page carries the generic card; the app then asks to sign in.
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                let html = res.body.string
                #expect(!html.contains("Taxes 2026"))
                #expect(self.meta(html, "og:description") == "Sign in to Attic to open it.")
                #expect(self.meta(html, "og:image") == "\(Self.home)/files/\(link.token)/preview.jpg")
            }
            let page = try await WebJSON.link(app, link.token)
            #expect(page.status == .unauthorized)
            #expect(page.code == "needsSignIn")
            #expect(!page.body.contains("Taxes 2026"))
            // So does the sign-in page it sends people to.
            try await app.testing().test(.GET, "login?next=%2Ffiles%2F\(link.token)") { res in
                let html = res.body.string
                #expect(!html.contains("Taxes 2026"))
                #expect(self.meta(html, "og:description") == "Sign in to Attic to open it.")
                #expect(self.meta(html, "og:image") == "\(Self.home)/files/\(link.token)/preview.jpg")
            }
            // The link's downloads send people to sign in too.
            try await app.testing().test(.GET, "files/\(link.token)/download") { res in
                #expect(res.status == .seeOther)
                #expect(res.headers.first(name: .location)?.hasPrefix("/login?next=") == true)
            }
            try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                #expect(Data(buffer: res.body) == card)
            }
            // The sign-in page on its own has no tags.
            try await app.testing().test(.GET, "login") { res in
                #expect(res.status == .ok)
                #expect(self.meta(res.body.string, "og:title") == nil)
            }
        }
    }

    // MARK: Link settings

    @Test func expiredAndRevokedLinksHaveNoPreview() async throws {
        try await self.withLinkApp { app, client in
            let file = try await client.upload(Data("x".utf8), name: "a.jpg")
            let link = try await self.link(client, file.id)
            let record = try #require(try await ShareLinkRecord.query(on: app.db).filter(\.$token == link.token).first())
            record.expiresAt = Date().addingTimeInterval(-60)
            try await record.update(on: app.db)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(self.meta(res.body.string, "og:image") == nil)
            }
            let page = try await WebJSON.link(app, link.token)
            #expect(page.status == .gone)
            #expect(page.code == "expired")
            try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                #expect(res.status == .gone)
            }

            let other = try await client.upload(Data("x".utf8), name: "b.jpg")
            let revoked = try await self.link(client, other.id)
            #expect(try await client.status(.DELETE, Endpoint.link(revoked.id)) == .noContent)
            try await app.testing().test(.GET, "files/\(revoked.token)/preview.jpg") { res in
                #expect(res.status == .gone)
            }
            try await app.testing().test(.GET, "files/nosuchtoken/preview.jpg") { res in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test func linksTurnedOffHaveNoPreview() async throws {
        try await self.withLinkApp { app, client in
            let file = try await client.upload(Data("x".utf8), name: "a.jpg")
            let link = try await self.link(client, file.id)
            _ = try await app.settings.update { $0.publicLinksEnabled = false }
            try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test func aViewOnlyLinkStillHasAPreview() async throws {
        try await self.withLinkApp { app, client in
            let file = try await client.upload(Data("x".utf8), name: "Movie.mov")
            let link = try await self.link(client, file.id, download: false)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(self.meta(res.body.string, "og:title") == "Movie.mov")
            }
            try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                #expect(res.status == .ok)
                #expect(res.headers.contentType == .jpeg)
            }
        }
    }

    @Test func somethingOutsideTheLinkHasNoPreview() async throws {
        try await self.withLinkApp { app, client in
            let shared = try await client.folder("Shared")
            let diary = try await client.upload(Data("x".utf8), name: "diary.jpg")
            let link = try await self.link(client, shared.id)
            try await app.testing().test(.GET, "files/\(link.token)/i/\(diary.id.uuidString)/preview.jpg") { res in
                #expect(res.status == .notFound)
            }
        }
    }

    // MARK: Fallbacks

    @Test func withoutToolsEveryKindGetsTheBundledCard() async throws {
        try await self.withLinkApp { app, client in
            let card = try self.bundledCard(app)
            for name in ["photo.heic", "clip.mp4", "song.mp3", "doc.pdf", "notes.zip"] {
                let file = try await client.upload(Data("not really".utf8), name: name)
                let link = try await self.link(client, file.id)
                try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                    #expect(res.status == .ok, "\(name)")
                    #expect(Data(buffer: res.body) == card, "\(name)")
                }
            }
        }
    }

    @Test func brokenFilesFallBackToACard() async throws {
        let tools = PreviewTools.find()
        guard tools.vips != nil else { return }
        try await self.withLinkApp(tools: tools) { app, client in
            let card = try self.bundledCard(app)
            for name in ["photo.jpg", "clip.mp4", "song.mp3", "doc.pdf"] {
                let file = try await client.upload(Data("this is not a \(name)".utf8), name: name)
                let link = try await self.link(client, file.id)
                try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                    #expect(res.status == .ok)
                    #expect(JPEG.size(Data(buffer: res.body)) == JPEG.Size(width: 1200, height: 630), "\(name)")
                    #expect(Data(buffer: res.body) != card, "\(name) should get its own card")
                }
            }
        }
    }

    @Test func theCardEscapesAndWrapsNames() throws {
        let svg = PreviewCard.svg(.init(name: "<b>&\"Tom's\"</b>", label: "TXT · 1 KB", footer: "Shared from A&B", icon: "text"), resources: "/nowhere/")
        #expect(svg.contains("&lt;b&gt;&amp;&quot;Tom&apos;s&quot;&lt;/b&gt;"))
        #expect(svg.contains("Shared from A&amp;B"))
        #expect(!svg.contains("<b>"))

        let lines = PreviewCard.lines("CleanShot 2026-12-12 at 12.27.39 PM.png")
        #expect(lines.count <= PreviewCard.maxLines)
        #expect(lines.allSatisfy { $0.count <= PreviewCard.lineLength })
        #expect(lines.joined(separator: " ").contains("CleanShot"))

        let long = PreviewCard.lines(String(repeating: "a", count: 300) + ".png")
        #expect(long.count == PreviewCard.maxLines)
        #expect(long.last?.hasSuffix("…") == true || long.joined().contains("…"))
        #expect(PreviewCard.lines("x.txt") == ["x.txt"])
    }

    /// The private card is the same on every server, so it doubles as the bundled
    /// `link-card.jpg`. To redraw that file: run this test with ATTIC_PRIVATE_CARD_SVG set to a
    /// path, then `vips copy <path> link-card.jpg[Q=85,strip]` in the Alpine image.
    @Test func thePrivateCardNamesNoServer() throws {
        let svg = PreviewCard.svg(PreviewImages.privateContent, resources: FileManager.default.currentDirectoryPath + "/Resources/")
        #expect(svg.contains("PRIVATE LINK"))
        #expect(svg.contains("Shared with Attic"))
        if let path = ProcessInfo.processInfo.environment["ATTIC_PRIVATE_CARD_SVG"] {
            try svg.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    @Test func subprocessesTimeOutAndNeverUseAShell() async throws {
        let start = ContinuousClock.now
        #expect(await Subprocess.run("/bin/sleep", ["10"], timeout: .milliseconds(200)) == false)
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(await Subprocess.run("/no/such/tool", []) == false)
        // Arguments go straight to the program: no shell expands them.
        #expect(await Subprocess.run("/bin/test", ["$(echo x)", "=", "x"]) == false)
        #expect(await Subprocess.run("/bin/test", ["a", "=", "a"]) == true)
    }

    // MARK: Drawing, where vips and ffmpeg are installed

    static let hasTools = PreviewTools.find().vips != nil && PreviewTools.find().ffmpeg != nil

    @Test(.enabled(if: hasTools)) func eachKindIsDrawn() async throws {
        let tools = PreviewTools.find()
        let vips = try #require(tools.vips), ffmpeg = try #require(tools.ffmpeg)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attic-previews-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }

        // Sample files, made with the same tools.
        func make(_ tool: String, _ arguments: [String]) async throws {
            #expect(await Subprocess.run(tool, arguments, timeout: .seconds(60)), "\(arguments)")
        }
        try await make(vips, ["black", "\(folder)/photo.png", "1600", "1200", "--bands", "3"])
        try await make(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=duration=3:size=640x360:rate=10", "\(folder)/clip.mp4"])
        try await make(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=500x500", "-frames:v", "1", "\(folder)/cover.jpg"])
        try await make(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=duration=1", "-i", "\(folder)/cover.jpg",
                                "-map", "0:a", "-map", "1:v", "-c:v", "copy", "-disposition:v", "attached_pic", "\(folder)/song.mp3"])
        try await make(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=duration=1", "\(folder)/plain.wav"])
        try Self.minimalPDF.write(toFile: "\(folder)/doc.pdf", atomically: true, encoding: .ascii)
        // Many vips builds decode HEIC but can't write it; test it where they can.
        let hasHEIC = await Subprocess.run(vips, ["copy", "\(folder)/photo.png", "\(folder)/photo.heic"])
        try Data("PK".utf8).write(to: URL(fileURLWithPath: "\(folder)/files.zip"))

        let resources = FileManager.default.currentDirectoryPath + "/Resources/"
        let images = PreviewImages(folder: folder + "/cache", resources: resources, tools: tools)
        var drawn: Set<Data> = []
        let names = ["photo.png", "clip.mp4", "song.mp3", "plain.wav", "doc.pdf", "files.zip", "Folder"] + (hasHEIC ? ["photo.heic"] : [])
        for name in names {
            let isFolder = name == "Folder"
            let path = await images.image(for: .init(
                itemID: UUID(), name: name, kind: isFolder ? .folder : .file, size: 1000, modifiedAt: Date(),
                contentHash: nil, path: isFolder ? nil : "\(folder)/\(name)", childCount: isFolder ? 3 : nil, serverName: "Intersect",
            ))
            #expect(path.hasPrefix(folder + "/cache/"), "\(name) fell back to the bundled card")
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            // Photos and video frames keep their shape; everything else is a 1200×630 card.
            let expected = switch name {
            case "photo.png", "photo.heic": JPEG.Size(width: 1200, height: 900)
            case "clip.mp4": JPEG.Size(width: 640, height: 360)
            default: JPEG.Size(width: 1200, height: 630)
            }
            #expect(JPEG.size(data) == expected, "\(name)")
            drawn.insert(data)
            if let out = ProcessInfo.processInfo.environment["ATTIC_PREVIEW_SAMPLES"] {
                try? data.write(to: URL(fileURLWithPath: "\(out)/\(name).jpg"))
            }
        }
        #expect(drawn.count == names.count)

        // The second time comes from the cache.
        let id = UUID()
        let subject = PreviewImages.Subject(itemID: id, name: "photo.png", kind: .file, size: 1, modifiedAt: Date(timeIntervalSince1970: 1),
                                            contentHash: "a", path: "\(folder)/photo.png", childCount: nil, serverName: "Intersect")
        let first = await images.image(for: subject)
        #expect(await images.image(for: subject) == first)
        // A new version replaces the old picture.
        var changed = subject
        changed.contentHash = "b"
        let second = await images.image(for: changed)
        #expect(second != first)
        #expect(!FileManager.default.fileExists(atPath: first))
        #expect(await images.privateCard().hasPrefix(folder + "/cache/private-"))
    }

    @Test(.enabled(if: hasTools)) func anImageLinkShowsTheWholePictureAtItsOwnSize() async throws {
        let tools = PreviewTools.find()
        let vips = try #require(tools.vips)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attic-portrait-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(await Subprocess.run(vips, ["black", "\(folder)/tall.jpg", "1000", "2000", "--bands", "3"]))
        let photo = try Data(contentsOf: URL(fileURLWithPath: "\(folder)/tall.jpg"))

        try await self.withLinkApp(tools: tools) { app, client in
            let file = try await client.upload(photo, name: "Screenshot.jpg")
            let link = try await self.link(client, file.id)
            try await app.testing().test(.GET, "files/\(link.token)") { res in
                #expect(self.meta(res.body.string, "og:image:width") == "600")
                #expect(self.meta(res.body.string, "og:image:height") == "1200")
            }
            try await app.testing().test(.GET, "files/\(link.token)/preview.jpg") { res in
                #expect(JPEG.size(Data(buffer: res.body)) == JPEG.Size(width: 600, height: 1200))
            }
        }
    }

    static let minimalPDF = """
    %PDF-1.4
    1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
    2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
    3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >> endobj
    4 0 obj << /Length 44 >> stream
    BT /F1 48 Tf 72 700 Td (Hello Attic) Tj ET
    endstream endobj
    5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
    trailer << /Root 1 0 R >>
    %%EOF
    """
}

/// A JPEG's size, read the way the server reads it.
enum JPEG {
    struct Size: Equatable {
        var width: Int
        var height: Int
    }

    static func size(_ data: Data) -> Size? {
        PreviewImages.size(ofJPEG: data).map { Size(width: $0.width, height: $0.height) }
    }
}
