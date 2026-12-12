import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

struct TreeTests {
    @Test func foldersAndFilesLandOnDiskWithTheirIDs() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let file = try await client.upload(Data("hello".utf8), name: "hello.txt", in: docs.id)
            let path = app.attic.usersPath + "/anthony/Documents/hello.txt"
            #expect(FileManager.default.contents(atPath: path) == Data("hello".utf8))
            #expect(DiskIO.readID(path) == file.id)
            #expect(file.parentID == docs.id)
            #expect(file.size == 5)
            #expect(try await client.download(file.id) == Data("hello".utf8))
        }
    }

    @Test func renamingAFolderKeepsChildrenAndIDs() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let file = try await client.upload(Data("a".utf8), name: "a.txt", in: docs.id)
            let renamed: ItemDTO = try await client.send(
                .PATCH,
                Endpoint.item(docs.id),
                body: UpdateItemRequest(name: "Papers", baseMetadataVersion: docs.metadataVersion),
            )
            #expect(renamed.name == "Papers")
            #expect(renamed.metadataVersion == docs.metadataVersion + 1)
            let child: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(child.parentID == docs.id)
            #expect(FileManager.default.fileExists(atPath: app.attic.usersPath + "/anthony/Papers/a.txt"))
        }
    }

    @Test func staleRenameIsAConflictWithTheServersItem() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let _: ItemDTO = try await client.send(.PATCH, Endpoint.item(docs.id), body: UpdateItemRequest(name: "One"))
            let error = try await client.error(
                .PATCH,
                Endpoint.item(docs.id),
                body: UpdateItemRequest(name: "Two", baseMetadataVersion: docs.metadataVersion),
            )
            #expect(error.error == .versionConflict)
            #expect(error.item?.name == "One")
        }
    }

    @Test func aFolderCantMoveIntoItself() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let outer = try await client.folder("Outer")
            let inner = try await client.folder("Inner", in: outer.id)
            let error = try await client.error(.PATCH, Endpoint.item(outer.id), body: UpdateItemRequest(parentID: inner.id))
            #expect(error.error == .badRequest)
        }
    }

    @Test func namesAreValidatedAndUnique() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            _ = try await client.folder("Photos")
            #expect(try await client.error(.POST, Endpoint.items, body: CreateFolderRequest(parentID: client.root, name: "Photos")).error == .nameTaken)
            #expect(try await client.error(.POST, Endpoint.items, body: CreateFolderRequest(parentID: client.root, name: "a/b")).error == .invalidName)
            #expect(try await client.error(.POST, Endpoint.items, body: CreateFolderRequest(parentID: client.root, name: ".DS_Store")).error == .invalidName)
        }
    }

    @Test func trashAndRestoreBringBackTheWholeFolder() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let file = try await client.upload(Data("keep me".utf8), name: "keep.txt", in: docs.id)
            #expect(try await client.status(.DELETE, Endpoint.item(docs.id)) == .noContent)
            #expect(try await client.children().isEmpty)
            #expect(try await client.status(.GET, Endpoint.item(file.id)) == .notFound)
            let trash: [TrashEntryDTO] = try await client.send(.GET, Endpoint.trash)
            #expect(trash.map(\.id) == [docs.id])

            // Something new took the name in the meantime.
            _ = try await client.folder("Documents")
            let restored: ItemDTO = try await client.send(.POST, Endpoint.restoreTrash(docs.id))
            #expect(restored.name == "Documents (restored)")
            #expect(try await client.download(file.id) == Data("keep me".utf8))
        }
    }

    @Test func searchFindsByNameAndType() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            try await client.upload(Data("x".utf8), name: "Beach.jpg")
            try await client.upload(Data("x".utf8), name: "Beach notes.txt")
            let all: [ItemDTO] = try await client.send(.GET, Endpoint.search + "?q=beach")
            #expect(all.count == 2)
            let images: [ItemDTO] = try await client.send(.GET, Endpoint.search + "?q=beach&type=image")
            #expect(images.map(\.name) == ["Beach.jpg"])
        }
    }

    @Test func membersCantSeeEachOthersFiles() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let secret = try await owner.upload(Data("diary".utf8), name: "diary.txt")
            #expect(try await mia.status(.GET, Endpoint.item(secret.id)) == .notFound)
            #expect(try await mia.status(.GET, Endpoint.content(secret.id)) == .notFound)
            #expect(try await mia.status(.DELETE, Endpoint.item(secret.id)) == .notFound)
        }
    }
}
