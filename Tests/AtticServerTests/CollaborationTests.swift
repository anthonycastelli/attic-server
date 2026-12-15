import AtticAPI
@testable import AtticServer
import Crypto
import Foundation
import Testing
import VaporTesting

struct CollaborationTests {
    @Test func starsShowOnItemsAndInStarredAndRecent() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let old = try await client.upload(Data("a".utf8), name: "old.txt", in: docs.id)
            try await Task.sleep(for: .milliseconds(20))
            let new = try await client.upload(Data("b".utf8), name: "new.txt", in: docs.id)

            let starred: ItemDTO = try await client.send(.PUT, Endpoint.star(old.id))
            #expect(starred.isStarred == true)
            let listed: [ItemDTO] = try await client.send(.GET, Endpoint.starred)
            #expect(listed.map(\.id) == [old.id])
            #expect(try await client.children(docs.id).first { $0.id == old.id }?.isStarred == true)

            let recent: [ItemDTO] = try await client.send(.GET, Endpoint.recent)
            #expect(recent.prefix(2).map(\.id) == [new.id, old.id])

            let unstarred: ItemDTO = try await client.send(.DELETE, Endpoint.star(old.id))
            #expect(unstarred.isStarred == false)
            // A trashed star doesn't show.
            _ = try await client.send(.PUT, Endpoint.star(new.id)) as ItemDTO
            _ = try await client.status(.DELETE, Endpoint.item(new.id))
            let after: [ItemDTO] = try await client.send(.GET, Endpoint.starred)
            #expect(after.isEmpty)
        }
    }

    @Test func uploadsToASharedFolderNotifyTheOthersFoldedTogether() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let family = try await owner.folder("Family")
            let _: SharingInfoDTO = try await owner.send(.POST, Endpoint.shareFolder(family.id), body: ShareFolderRequest(username: "mia", role: .editor))

            for index in 1 ... 3 {
                _ = try await mia.upload(Data("\(index)".utf8), name: "photo \(index).jpg", in: family.id)
            }
            let page: NotificationsPage = try await owner.send(.GET, Endpoint.notifications)
            #expect(page.unreadCount == 1)
            #expect(page.notifications.first?.text == "Mia added 3 files to Family")
            #expect(page.notifications.first?.itemID == family.id)
            // Your own uploads don't notify you.
            let miaPage: NotificationsPage = try await mia.send(.GET, Endpoint.notifications)
            #expect(miaPage.notifications.isEmpty)

            let read: NotificationsPage = try await owner.send(.POST, Endpoint.readNotifications, body: ReadNotificationsRequest())
            #expect(read.unreadCount == 0)
            // Once read, the next upload starts a new one.
            _ = try await mia.upload(Data("4".utf8), name: "photo 4.jpg", in: family.id)
            let next: NotificationsPage = try await owner.send(.GET, Endpoint.notifications)
            #expect(next.unreadCount == 1)
            #expect(next.notifications.first?.text == "Mia added “photo 4.jpg” to Family")
        }
    }

    @Test func commentsNotifyMentionsAndTheOwner() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let sam = try await TestClient.member(app, username: "sam")
            let family = try await owner.folder("Family")
            for name in ["mia", "sam"] {
                let _: SharingInfoDTO = try await owner.send(.POST, Endpoint.shareFolder(family.id), body: ShareFolderRequest(username: name, role: .editor))
            }
            let file = try await owner.upload(Data("menu".utf8), name: "menu.txt", in: family.id)

            let comment: CommentDTO = try await mia.send(.POST, Endpoint.comments(file.id), body: CreateCommentRequest(body: "Looks good, @sam can you bring dessert?"))
            #expect(comment.authorName == "Mia")
            #expect(comment.canDelete)

            let samPage: NotificationsPage = try await sam.send(.GET, Endpoint.notifications)
            // Newest first: the mention, then Anthony adding the file.
            #expect(samPage.notifications.map(\.kind) == [.mention, .added])
            let ownerPage: NotificationsPage = try await owner.send(.GET, Endpoint.notifications)
            #expect(ownerPage.notifications.map(\.kind) == [.comment])
            #expect(ownerPage.notifications.first?.text.hasPrefix("Mia commented on menu.txt") == true)

            let comments: [CommentDTO] = try await sam.send(.GET, Endpoint.comments(file.id))
            #expect(comments.map(\.body) == ["Looks good, @sam can you bring dessert?"])
            #expect(comments.first?.canDelete == false)
            #expect(try await sam.status(.DELETE, Endpoint.comment(comment.id)) == .forbidden)
            // The folder's owner can remove anyone's comment.
            #expect(try await owner.status(.DELETE, Endpoint.comment(comment.id)) == .noContent)

            #expect(try await mia.error(.POST, Endpoint.comments(file.id), body: CreateCommentRequest(body: "  ")).error == .badRequest)
        }
    }

    @Test func mentionsAreFoundInText() {
        #expect(Store.mentions(in: "hey @Mia and @sam.") == ["mia", "sam"])
        #expect(Store.mentions(in: "mail me at a@b.com") == [])
        #expect(Store.mentions(in: "@ nobody") == [])
    }

    @Test func aFileRequestTakesFilesButShowsNothing() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let inbox = try await owner.folder("Inbox")
            _ = try await owner.upload(Data("private".utf8), name: "secret.txt", in: inbox.id)
            let link: ShareLinkDTO = try await owner.send(
                .POST, Endpoint.itemLinks(inbox.id),
                body: CreateShareLinkRequest(kind: .public, allowDownload: false, isFileRequest: true),
            )
            #expect(link.isFileRequest == true)
            let token = link.token

            let requestPage = try await WebJSON.link(app, token)
            #expect(requestPage.status == .ok)
            #expect(requestPage["kind"] as? String == "request")
            #expect((requestPage["request"] as? [String: Any])?["askedBy"] as? String == "Anthony")
            #expect(!requestPage.body.contains("secret.txt"))
            let inside = try await WebJSON.link(app, token, item: inbox.id)
            #expect(inside.status == .ok)
            #expect(inside["kind"] as? String == "request")
            #expect(!inside.body.contains("secret.txt"))
            // Apps drawing a preview get only the generic card.
            try await app.testing().test(.GET, "files/\(token)") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains("A private link – shared from Attic"))
                #expect(!res.body.string.contains("Inbox"))
            }

            let content = Data("from grandma".utf8)
            let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
            var session: UploadSessionDTO?
            try await app.testing().test(.POST, "files/\(token)/uploads", beforeRequest: { req in
                try req.content.encode(SharePageController.StartRequestUpload(name: "secret.txt", size: Int64(content.count), sha256: hash))
            }) { res in
                session = try? res.content.decode(UploadSessionDTO.self)
                #expect(res.status == .ok)
            }
            let id = try #require(session?.id)
            try await app.testing().test(.PUT, "files/\(token)/uploads/\(id.uuidString)/0", beforeRequest: { req in
                req.body = .init(data: content)
            }) { res in #expect(res.status == .ok) }
            try await app.testing().test(.POST, "files/\(token)/uploads/\(id.uuidString)/commit", beforeRequest: { req in
                try req.content.encode(["sender": "Grandma"])
            }) { res in #expect(res.status == .created) }

            // It landed beside the existing file without replacing it.
            let names = try await owner.children(inbox.id).map(\.name).sorted()
            #expect(names == ["secret 2.txt", "secret.txt"])
            let page: NotificationsPage = try await owner.send(.GET, Endpoint.notifications)
            #expect(page.notifications.first?.text == "Grandma sent “secret 2.txt” to Inbox")
            let links: [ShareLinkDTO] = try await owner.send(.GET, Endpoint.itemLinks(inbox.id))
            #expect(links.first?.uploadCount == 1)
            #expect(links.first?.viewCount == 1)
        }
    }

    @Test func downloadsStopAtTheLinksLimit() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let file = try await owner.upload(Data("once".utf8), name: "once.txt")
            let link: ShareLinkDTO = try await owner.send(
                .POST, Endpoint.itemLinks(file.id),
                body: CreateShareLinkRequest(kind: .public, maxDownloads: 1),
            )
            try await app.testing().test(.GET, "files/\(link.token)/download") { res in
                #expect(res.status == .ok)
            }
            try await app.testing().test(.GET, "files/\(link.token)/download") { res in
                #expect(res.status == .gone)
            }
            // The page still opens, without a download button.
            let page = try await WebJSON.link(app, link.token)
            #expect(page.status == .ok)
            #expect(page["canDownload"] as? Bool == false)
            #expect(page["downloadsUsedUp"] as? Bool == true)
            #expect(!page.body.contains("/files/\(link.token)/download"))
            let fileRequestOnFile = try await owner.error(.POST, Endpoint.itemLinks(file.id),
                                                          body: CreateShareLinkRequest(kind: .public, isFileRequest: true))
            #expect(fileRequestOnFile.error == .badRequest)
        }
    }
}
