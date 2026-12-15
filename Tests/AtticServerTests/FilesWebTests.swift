import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import Vapor
import VaporTesting

/// The web app's files pages: what `/api/v1/web/...` gives each one.
struct FilesWebTests {
    let web = WebTests()

    struct Answer {
        var status: HTTPStatus
        var body: Any?
        var object: [String: Any] { self.body as? [String: Any] ?? [:] }
        var array: [[String: Any]] { self.body as? [[String: Any]] ?? [] }
    }

    /// GETs `/api/v1/<path>` signed in with the web session cookie (or not, with nil).
    static func json(_ app: Application, _ path: String, cookie: String?) async throws -> Answer {
        var answer = Answer(status: .ok)
        let headers = cookie.map { WebTests().cookieHeaders($0) } ?? [:]
        try await app.testing().test(.GET, "api/v1/" + path, headers: headers) { res in
            answer = Answer(status: res.status, body: try? JSONSerialization.jsonObject(with: Data(buffer: res.body)))
            if res.status == .ok { #expect(res.headers.first(name: .cacheControl) == "no-store") }
        }
        return answer
    }

    /// A file's preview, from its page's data.
    static func preview(_ app: Application, _ id: UUID, cookie: String) async throws -> [String: Any] {
        let page = try await self.json(app, "web/browse/\(id.uuidString)", cookie: cookie)
        #expect(page.status == .ok)
        let file = try #require(page.object["file"] as? [String: Any])
        return try #require(file["preview"] as? [String: Any])
    }

    static func names(_ rows: Any?) -> [String] {
        (rows as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }

    @Test func aFolderListsFoldersFirstWithItsCrumbs() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Docs")
            let taxes = try await client.folder("Taxes", in: docs.id)
            _ = try await client.upload(Data("abc".utf8), name: "a note.txt", in: docs.id)
            _ = try await client.folder("Zebra", in: docs.id)
            let cookie = try await self.web.signIn(app)

            let page = try await Self.json(app, "web/browse/\(docs.id.uuidString)", cookie: cookie)
            #expect(page.object["kind"] as? String == "folder")
            #expect(Self.names(page.object["crumbs"]) == ["My Attic"])
            let folder = try #require(page.object["folder"] as? [String: Any])
            #expect(folder["name"] as? String == "Docs")
            #expect(folder["summary"] as? String == "3 items · 3 bytes")
            #expect(folder["canWrite"] as? Bool == true)
            #expect(folder["canShareWith"] as? Bool == true)
            #expect(folder["canRequestFiles"] as? Bool == true)
            #expect(Self.names(folder["items"]) == ["Taxes", "Zebra", "a note.txt"])
            let row = try #require((folder["items"] as? [[String: Any]])?.first)
            #expect(row["href"] as? String == "/browse/\(taxes.id.uuidString)")
            #expect(row["icon"] as? String == "folder")
            #expect(row["size"] as? String == "—")

            // The top folder can't be shared with people or have files asked for.
            let root = try await Self.json(app, "web/browse", cookie: cookie)
            let top = try #require(root.object["folder"] as? [String: Any])
            #expect(top["name"] as? String == "My Attic")
            #expect(top["canShareWith"] as? Bool == false)
            #expect(top["canRequestFiles"] as? Bool == false)
            #expect((root.object["crumbs"] as? [Any])?.isEmpty == true)
        }
    }

    @Test func someoneElsesItemsArentThere() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let secret = try await mia.folder("Secret")
            let file = try await mia.upload(Data("shh".utf8), name: "diary.txt", in: secret.id)
            let cookie = try await self.web.signIn(app)
            for path in ["web/browse/\(secret.id.uuidString)", "web/browse/\(file.id.uuidString)",
                         "web/deleted/\(secret.id.uuidString)", "web/rewind/\(secret.id.uuidString)"] {
                let answer = try await Self.json(app, path, cookie: cookie)
                #expect(answer.status == .notFound || answer.status == .forbidden, "\(path)")
            }
            // Its bytes aren't either.
            try await app.testing().test(.GET, "download/\(file.id.uuidString)", headers: self.web.cookieHeaders(cookie)) { res in
                #expect(res.status != .ok)
            }
            _ = owner
        }
    }

    @Test func aViewerCantRewindOrRequestFiles() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "mia")
            let recipes = try await owner.folder("Recipes")
            let _: SharingInfoDTO = try await owner.send(.POST, Endpoint.shareFolder(recipes.id), body: ShareFolderRequest(username: "mia", role: .viewer))
            let cookie = try await WebSession.cookie(app, username: "mia", password: "another good password")

            let page = try await Self.json(app, "web/browse/\(recipes.id.uuidString)", cookie: cookie)
            let folder = try #require(page.object["folder"] as? [String: Any])
            #expect(folder["canWrite"] as? Bool == false)
            #expect(folder["canRequestFiles"] as? Bool == false)
            #expect(try await Self.json(app, "web/rewind/\(recipes.id.uuidString)", cookie: cookie).status == .notFound)

            // The owner can, and sees where it is.
            let mine = try await WebSession.cookie(app)
            let rewind = try await Self.json(app, "web/rewind/\(recipes.id.uuidString)", cookie: mine)
            #expect(rewind.status == .ok)
            #expect(Self.names(rewind.object["crumbs"]) == ["My Attic", "Recipes"])
            #expect(rewind.object["trashDays"] as? Int == 30)
        }
    }

    @Test func aFilesPageHasLinksCommentsAndVersions() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Docs")
            let first = try await client.upload(Data("one".utf8), name: "plan.txt", in: docs.id)
            _ = try await client.upload(Data("two!".utf8), name: "plan.txt", replacing: first, base: first.contentVersion)
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(first.id), body: ShareTests.publicLink, expect: .created)
            let _: CommentDTO = try await client.send(.POST, Endpoint.comments(first.id), body: CreateCommentRequest(body: "Looks good"))
            let cookie = try await self.web.signIn(app)

            let page = try await Self.json(app, "web/browse/\(first.id.uuidString)", cookie: cookie)
            #expect(page.object["title"] as? String == "plan.txt")
            #expect(Self.names(page.object["crumbs"]) == ["My Attic", "Docs"])
            let file = try #require(page.object["file"] as? [String: Any])
            #expect(file["backHref"] as? String == "/browse/\(docs.id.uuidString)")
            let item = try #require(file["item"] as? [String: Any])
            #expect(item["canRename"] as? Bool == true)
            #expect(item["size"] as? String == "4 bytes")
            let links = file["links"] as? [[String: Any]] ?? []
            #expect(links.map { $0["url"] as? String } == [link.url.absoluteString])
            #expect((links.first?["summary"] as? String)?.hasPrefix("Public") == true)
            let comments = file["comments"] as? [[String: Any]] ?? []
            #expect(comments.first?["body"] as? String == "Looks good")
            #expect(comments.first?["initials"] as? String == "A")
            #expect(comments.first?["canDelete"] as? Bool == true)
            let versions = file["versions"] as? [[String: Any]] ?? []
            #expect(versions.count == 1)
            #expect(versions.first?["size"] as? String == "3 bytes")
            let details = (file["preview"] as? [String: Any])?["details"] as? [[String: Any]] ?? []
            #expect(details.contains { $0["label"] as? String == "Versions" && $0["value"] as? String == "2" })
        }
    }

    @Test func searchStarredAndRecent() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let lake = try await client.upload(Data("sunset".utf8), name: "Lake sunset.jpg")
            _ = try await client.upload(Data("plans".utf8), name: "Budget.txt")
            let cookie = try await self.web.signIn(app)

            let search = try await Self.json(app, "web/search?q=lake", cookie: cookie)
            #expect(search.object["heading"] as? String == "Search for “lake”")
            #expect(search.object["summary"] as? String == "1 results")
            #expect(Self.names(search.object["items"]) == ["Lake sunset.jpg"])

            let empty = try await Self.json(app, "web/starred", cookie: cookie)
            #expect(empty.object["summary"] as? String == "Star files and folders to keep them here.")
            let _: ItemDTO = try await client.send(.PUT, Endpoint.star(lake.id))
            let starred = try await Self.json(app, "web/starred", cookie: cookie)
            #expect(starred.object["summary"] as? String == "1 item")
            #expect((starred.object["items"] as? [[String: Any]])?.first?["isStarred"] as? Bool == true)

            let recent = try await Self.json(app, "web/recent", cookie: cookie)
            #expect(Set(Self.names(recent.object["items"])) == ["Lake sunset.jpg", "Budget.txt"])
        }
    }

    @Test func trashDeletedAndLinks() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Docs")
            let gone = try await client.upload(Data("old".utf8), name: "old.txt", in: docs.id)
            let kept = try await client.upload(Data("keep".utf8), name: "keep.txt", in: docs.id)
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(kept.id), body: ShareTests.publicLink, expect: .created)
            #expect(try await client.status(.DELETE, Endpoint.item(gone.id)) == .noContent)
            let cookie = try await self.web.signIn(app)

            let trash = try await Self.json(app, "web/trash", cookie: cookie)
            #expect(trash.object["trashDays"] as? Int == 30)
            #expect(Self.names(trash.object["rows"]) == ["old.txt"])
            #expect((trash.object["rows"] as? [[String: Any]])?.first?["size"] as? String == "3 bytes")

            let deleted = try await Self.json(app, "web/deleted/\(docs.id.uuidString)", cookie: cookie)
            #expect(deleted.object["name"] as? String == "Docs")
            #expect(Self.names(deleted.object["rows"]) == ["old.txt"])

            let links = try await Self.json(app, "web/links", cookie: cookie)
            #expect(links.array.map { $0["itemName"] as? String } == ["keep.txt"])
            #expect(links.array.first?["url"] as? String == link.url.absoluteString)
            #expect(links.array.first?["itemID"] as? String == kept.id.uuidString)
        }
    }

    @Test func activityListsNotificationsAndMarksThemRead() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let photos = try await owner.folder("Photos")
            let _: SharingInfoDTO = try await owner.send(.POST, Endpoint.shareFolder(photos.id), body: ShareFolderRequest(username: "mia", role: .editor))
            _ = try await mia.upload(Data("jpg".utf8), name: "beach.jpg", in: photos.id)
            let cookie = try await self.web.signIn(app)
            let unread: NotificationsPage = try await owner.send(.GET, Endpoint.notifications)
            try #require(unread.unreadCount > 0)

            let activity = try await Self.json(app, "web/activity", cookie: cookie)
            #expect(activity.array.first?["unread"] as? Bool == true)
            #expect((activity.array.first?["text"] as? String)?.contains("Mia") == true)
            let after: NotificationsPage = try await owner.send(.GET, Endpoint.notifications)
            #expect(after.unreadCount == 0)
        }
    }

    @Test func storageShowsWhereTheSpaceWent() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let big = try await client.upload(Data(repeating: 1, count: 4000), name: "big.bin")
            _ = try await client.upload(Data(repeating: 2, count: 900), name: "copy one.txt")
            let folder = try await client.folder("Elsewhere")
            _ = try await client.upload(Data(repeating: 2, count: 900), name: "copy two.txt", in: folder.id)
            let cookie = try await self.web.signIn(app)

            let storage = try await Self.json(app, "web/storage", cookie: cookie)
            #expect(storage.status == .ok)
            #expect((storage.object["summary"] as? String)?.hasSuffix("used") == true)
            let largest = storage.object["largest"] as? [[String: Any]] ?? []
            #expect(largest.first?["name"] as? String == "big.bin")
            #expect(largest.first?["href"] as? String == "/item/\(big.id.uuidString)")
            #expect(largest.first?["folder"] as? String == "My Attic")
            let duplicates = storage.object["duplicates"] as? [[String: Any]] ?? []
            #expect(duplicates.count == 1)
            #expect(Self.names(duplicates.first?["files"]).sorted() == ["copy one.txt", "copy two.txt"])
            #expect(storage.object["duplicateTotal"] as? String == "900 bytes")
            #expect(storage.object["trash"] == nil)
            #expect(!(storage.object["segments"] as? [Any] ?? []).isEmpty)

            #expect(try await Self.json(app, "web/storage", cookie: nil).status == .unauthorized)
        }
    }
}
