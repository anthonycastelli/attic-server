import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

/// Edits made over SMB, simulated by writing to the data folder directly.
struct ReconcilerTests {
    func reconcile(_ app: Application) async throws -> Reconciler.Summary {
        try await Reconciler(store: app.store, logger: app.logger, settleInterval: 0).fullScan()
    }

    func home(_ app: Application) -> String { app.attic.usersPath + "/anthony" }

    @Test func newFilesAndFoldersAreIndexedWithIDs() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            try FileManager.default.createDirectory(atPath: self.home(app) + "/Scans", withIntermediateDirectories: true)
            try Data("page".utf8).write(to: URL(fileURLWithPath: self.home(app) + "/Scans/page1.pdf"))
            try Data("x".utf8).write(to: URL(fileURLWithPath: self.home(app) + "/.DS_Store"))
            let summary = try await self.reconcile(app)
            #expect(summary.created == 2)
            let scans = try #require(try await client.children().first { $0.name == "Scans" })
            let page = try #require(try await client.children(scans.id).first)
            #expect(page.name == "page1.pdf")
            #expect(DiskIO.readID(self.home(app) + "/Scans/page1.pdf") == page.id)
            // Nothing changed: nothing to do.
            #expect(try await self.reconcile(app) == Reconciler.Summary(foldersScanned: 2))
        }
    }

    @Test func renamesAndMovesKeepTheItemsID() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let a = try await client.folder("A")
            let b = try await client.folder("B")
            let file = try await client.upload(Data("report".utf8), name: "report.docx", in: a.id)
            let anchor = try await client.anchor()
            try FileManager.default.moveItem(
                atPath: self.home(app) + "/A/report.docx",
                toPath: self.home(app) + "/B/Final report.docx",
            )
            let summary = try await self.reconcile(app)
            #expect(summary.updated == 1 && summary.deleted == 0 && summary.created == 0)
            let moved: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(moved.parentID == b.id)
            #expect(moved.name == "Final report.docx")
            #expect(moved.contentVersion == file.contentVersion)
            let changes = try await client.changes(since: anchor)
            #expect(changes.items.map(\.id) == [file.id])
        }
    }

    @Test func editsBumpTheContentVersionAndDeletesAreSeen() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("one".utf8), name: "notes.txt")
            let path = self.home(app) + "/notes.txt"
            // Write in place, as most SMB clients do.
            let handle = try #require(FileHandle(forWritingAtPath: path))
            try handle.write(contentsOf: Data("one two".utf8))
            try handle.close()
            #expect(try await self.reconcile(app).updated == 1)
            let edited: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(edited.contentVersion == file.contentVersion + 1)
            #expect(edited.size == 7)

            try FileManager.default.removeItem(atPath: path)
            #expect(try await self.reconcile(app).deleted == 1)
            #expect(try await client.status(.GET, Endpoint.item(file.id)) == .notFound)
            let me: UserDTO = try await client.send(.GET, Endpoint.me)
            #expect(me.usedBytes == 0)
        }
    }

    @Test func anAtomicSaveIsAnEditOfTheSameItem() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("v1".utf8), name: "doc.pages")
            let path = self.home(app) + "/doc.pages"
            // An app writes a temp file, copies the attributes over and renames it in place.
            let temp = self.home(app) + "/.doc.pages.tmp"
            try Data("version 2".utf8).write(to: URL(fileURLWithPath: temp))
            DiskIO.writeID(file.id, to: temp)
            try DiskIO.rename(temp, path)
            #expect(try await self.reconcile(app).updated == 1)
            let saved: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(saved.contentVersion == file.contentVersion + 1)
            #expect(try await client.children().count == 1)
        }
    }

    @Test func aCopyThatCarriedTheAttributeBecomesANewItem() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("photo".utf8), name: "photo.jpg")
            try FileManager.default.copyItem(atPath: self.home(app) + "/photo.jpg", toPath: self.home(app) + "/photo copy.jpg")
            DiskIO.writeID(file.id, to: self.home(app) + "/photo copy.jpg")
            #expect(try await self.reconcile(app).created == 1)
            let children = try await client.children()
            #expect(children.count == 2)
            #expect(Set(children.map(\.id)).count == 2)
            #expect(children.first { $0.name == "photo.jpg" }?.id == file.id)
        }
    }

    @Test func aStrippedAttributeIsFoundByInode() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("abc".utf8), name: "a.txt")
            let path = self.home(app) + "/a.txt"
            #if canImport(Darwin)
                removexattr(path, DiskIO.idAttribute, XATTR_NOFOLLOW)
            #endif
            try FileManager.default.moveItem(atPath: path, toPath: self.home(app) + "/b.txt")
            #expect(try await self.reconcile(app).updated == 1)
            let renamed: ItemDTO = try await client.send(.GET, Endpoint.item(file.id))
            #expect(renamed.name == "b.txt")
            #expect(DiskIO.readID(self.home(app) + "/b.txt") == file.id)
        }
    }

    @Test func filesStillBeingWrittenWait() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            try Data("partial".utf8).write(to: URL(fileURLWithPath: self.home(app) + "/big.mov"))
            let summary = try await Reconciler(store: app.store, logger: app.logger, settleInterval: 60).fullScan()
            #expect(summary.unsettled == 1)
            #expect(summary.created == 0)
        }
    }
}
