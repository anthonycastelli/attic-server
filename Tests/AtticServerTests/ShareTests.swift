import AtticAPI
@testable import AtticServer
import Fluent
import Foundation
import Testing
import VaporTesting

struct ShareTests {
    static let publicLink = CreateShareLinkRequest(kind: .public, password: nil, expiresInDays: nil, requireSignIn: false, allowDownload: true)

    @Test func copyLinkTwiceGivesTheSameURL() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "Taxes 2025.pdf")
            let first: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: Self.publicLink, expect: .created)
            let second: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: Self.publicLink, expect: .created)
            #expect(first.id == second.id)
            #expect(first.url.path().hasSuffix("/files/\(first.token)"))
            #expect(first.isHomeOnly)
            let item: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(item.hasActiveLink)
        }
    }

    @Test func privateLinksNeedAPasswordAndExpire() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Lake House 2026")
            let noPassword = CreateShareLinkRequest(kind: .private, password: nil, expiresInDays: nil, requireSignIn: false, allowDownload: true)
            #expect(try await client.error(.POST, Endpoint.itemLinks(folder.id), body: noPassword).error == .badRequest)
            let withPassword = CreateShareLinkRequest(kind: .private, password: "lake-house", expiresInDays: nil, requireSignIn: false, allowDownload: true)
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(folder.id), body: withPassword, expect: .created)
            #expect(link.hasPassword)
            let days = try #require(link.expiresAt).timeIntervalSinceNow / 86400
            #expect((6.9...7.1).contains(days))
        }
    }

    @Test func revokingALinkClearsTheBadge() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: Self.publicLink, expect: .created)
            #expect(try await client.status(.DELETE, Endpoint.link(link.id)) == .noContent)
            let item: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(!item.hasActiveLink)
        }
    }

    @Test func adminsCanTurnLinksOff() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            try await app.settings.update { $0.publicLinksEnabled = false }
            #expect(try await client.error(.POST, Endpoint.itemLinks(file.id), body: Self.publicLink).error == .linksDisabled)
        }
    }

    @Test func sharingAFolderPutsItInTheMembersAttic() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let photos = try await owner.folder("Family Photos")
            let photo = try await owner.upload(Data("jpg".utf8), name: "beach.jpg", in: photos.id)
            let anchor = try await mia.anchor()

            let info: SharingInfoDTO = try await owner.send(
                .POST,
                Endpoint.shareFolder(photos.id),
                body: ShareFolderRequest(username: "mia", role: .editor),
            )
            #expect(info.members.map(\.username).sorted() == ["anthony", "mia"])

            // Mia sees it at the top of her Attic and learns it from the change feed.
            let children = try await mia.children()
            let shared = try #require(children.first { $0.name == "Family Photos" })
            #expect(shared.isShared)
            #expect(shared.parentID == mia.root)
            let changes = try await mia.changes(since: anchor)
            #expect(Set(changes.items.map(\.id)).isSuperset(of: [photos.id, photo.id]))

            // She can add to it; the owner sees her file.
            try await mia.upload(Data("new".utf8), name: "lake.jpg", in: photos.id)
            #expect(try await owner.children(photos.id).count == 2)

            // The owner still sees it in their own top folder.
            #expect(try await owner.children().contains { $0.id == photos.id })

            // Removing her takes it away again.
            let next = try await mia.anchor()
            #expect(try await owner.status(.DELETE, Endpoint.spaceMember(try #require(info.spaceID), mia.tokens.user.id)) == .noContent)
            #expect(try await mia.children().isEmpty)
            #expect(try await mia.changes(since: next).deletedIDs.contains(photos.id))
        }
    }

    @Test func viewersCantChangeASharedFolder() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let folder = try await owner.folder("Recipes")
            let _: SharingInfoDTO = try await owner.send(.POST, Endpoint.shareFolder(folder.id), body: ShareFolderRequest(username: "mia", role: .viewer))
            #expect(try await mia.status(.POST, Endpoint.items, body: CreateFolderRequest(parentID: folder.id, name: "Mine")) == .forbidden)
            let seen: ItemDTO = try await mia.send(.GET, Endpoint.item(folder.id))
            #expect(!seen.capabilities.canWrite)
        }
    }

    @Test func thePickerListsEveryoneElseWhoIsntDisabled() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "mia")
            _ = try await app.accounts.createUser(AdminCreateUserRequest(username: "zoe", displayName: "Zoe", quotaBytes: nil))
            _ = try await TestClient.member(app, username: "sam")
            let sam = try #require(try await UserRecord.query(on: app.db).filter(\.$username == "sam").first())
            sam.status = .disabled
            try await sam.update(on: app.db)

            let people: [PersonDTO] = try await owner.send(.GET, Endpoint.people)
            // Not the caller, not disabled accounts; invited people who haven't signed in yet are in.
            #expect(people.map(\.username) == ["mia", "zoe"])
        }
    }

    @Test func sharingInfoSaysWhoCanInvite() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let photos = try await owner.folder("Family Photos")
            let inside = try await owner.folder("2026", in: photos.id)
            let file = try await owner.upload(Data("x".utf8), name: "a.txt")

            var info: SharingInfoDTO = try await owner.send(.GET, Endpoint.itemSharing(photos.id))
            #expect(info.canInvite == true)
            info = try await owner.send(.GET, Endpoint.itemSharing(owner.root))
            #expect(info.canInvite == false)
            info = try await owner.send(.GET, Endpoint.itemSharing(file.id))
            #expect(info.canInvite == false)

            let _: SharingInfoDTO = try await owner.send(.POST, Endpoint.shareFolder(photos.id), body: ShareFolderRequest(username: "mia", role: .editor))
            info = try await owner.send(.GET, Endpoint.itemSharing(photos.id))
            #expect(info.canInvite == true)
            info = try await owner.send(.GET, Endpoint.itemSharing(inside.id))
            #expect(info.canInvite == false)
            // Mia is a member, not the owner.
            info = try await mia.send(.GET, Endpoint.itemSharing(photos.id))
            #expect(info.canInvite == false)
            #expect(info.members.count == 2)
        }
    }
}
