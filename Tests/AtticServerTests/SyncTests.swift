import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

struct SyncTests {
    @Test func uploadsSpanningSeveralChunksReassemble() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let data = Data((0..<(UploadSessionDTO.defaultChunkSize * 2 + 1234)).map { UInt8($0 % 251) })
            let item = try await client.upload(data, name: "big.bin")
            #expect(item.size == Int64(data.count))
            #expect(try await client.download(item.id) == data)
        }
    }

    @Test func aWrongHashIsRefusedAtCommit() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let session: UploadSessionDTO = try await client.send(
                .POST,
                Endpoint.uploads,
                body: CreateUploadRequest(parentID: client.root, name: "x.txt", size: 3, sha256: String(repeating: "0", count: 64)),
            )
            try await app.testing().test(.PUT, Endpoint.uploadChunk(session.id, 0), headers: client.headers, beforeRequest: { req in
                req.body = ByteBuffer(string: "abc")
            })
            #expect(try await client.error(.POST, Endpoint.commitUpload(session.id)).error == .hashMismatch)
        }
    }

    @Test func editingAFileKeepsTheOldVersion() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let first = try await client.upload(Data("one".utf8), name: "notes.txt")
            let second = try await client.upload(Data("two!".utf8), replacing: first)
            #expect(second.id == first.id)
            #expect(second.contentVersion == first.contentVersion + 1)
            let versions: [VersionDTO] = try await client.send(.GET, Endpoint.versions(first.id))
            #expect(versions.map(\.contentVersion) == [first.contentVersion])

            let restored: ItemDTO = try await client.send(.POST, Endpoint.restoreVersion(first.id, first.contentVersion))
            #expect(try await client.download(restored.id) == Data("one".utf8))
            // Versions count toward the quota.
            let me: UserDTO = try await client.send(.GET, Endpoint.me)
            #expect(me.usedBytes == 3 + 4 + 3)
        }
    }

    @Test func aStaleEditIsAConflict() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("base".utf8), name: "report.docx")
            _ = try await client.upload(Data("from the iPhone".utf8), replacing: file)
            let hash = String(repeating: "a", count: 64)
            let session: UploadSessionDTO = try await client.send(
                .POST,
                Endpoint.uploads,
                body: CreateUploadRequest(itemID: file.id, size: 0, sha256: hash, baseContentVersion: file.contentVersion),
            )
            let error = try await client.error(.POST, Endpoint.commitUpload(session.id))
            // An empty upload's hash is checked first; use a real one.
            #expect(error.error == .hashMismatch || error.error == .versionConflict)
            let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
            let real: UploadSessionDTO = try await client.send(
                .POST,
                Endpoint.uploads,
                body: CreateUploadRequest(itemID: file.id, size: 0, sha256: emptyHash, baseContentVersion: file.contentVersion),
            )
            let conflict = try await client.error(.POST, Endpoint.commitUpload(real.id))
            #expect(conflict.error == .versionConflict)
            #expect(conflict.item?.contentVersion == file.contentVersion + 1)
        }
    }

    @Test func quotaRefusesAnUploadBeforeAnyBytesAreSent() async throws {
        try await withTestApp { app in
            _ = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia", quota: 10)
            try await mia.upload(Data("12345678".utf8), name: "fits.txt")
            let error = try await mia.error(
                .POST,
                Endpoint.uploads,
                body: CreateUploadRequest(parentID: mia.root, name: "big.txt", size: 5, sha256: String(repeating: "0", count: 64)),
            )
            #expect(error.error == .quotaExceeded)
            #expect(try await mia.status(
                .POST,
                Endpoint.uploads,
                body: CreateUploadRequest(parentID: mia.root, name: "big.txt", size: 5, sha256: String(repeating: "0", count: 64)),
            ) == .insufficientStorage)
        }
    }

    @Test func trashCountsUntilItIsEmptied() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("0123456789".utf8), name: "ten.txt")
            #expect(try await client.status(.DELETE, Endpoint.item(file.id)) == .noContent)
            var me: UserDTO = try await client.send(.GET, Endpoint.me)
            #expect(me.usedBytes == 10)
            #expect(try await client.status(.DELETE, Endpoint.trash) == .noContent)
            me = try await client.send(.GET, Endpoint.me)
            #expect(me.usedBytes == 0)
        }
    }

    @Test func changeFeedReportsUpsertsAndDeletesSinceTheAnchor() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let start = try await client.anchor()
            let docs = try await client.folder("Documents")
            let file = try await client.upload(Data("x".utf8), name: "x.txt", in: docs.id)
            var changes = try await client.changes(since: start)
            #expect(Set(changes.items.map(\.id)) == [docs.id, file.id])
            #expect(changes.deletedIDs.isEmpty)

            let next = changes.anchor
            #expect(try await client.status(.DELETE, Endpoint.item(docs.id)) == .noContent)
            changes = try await client.changes(since: next)
            #expect(Set(changes.deletedIDs) == [docs.id, file.id])
            #expect(changes.items.isEmpty)

            // Nothing new: same anchor, nothing to report.
            let idle = try await client.changes(since: changes.anchor)
            #expect(idle.items.isEmpty && idle.deletedIDs.isEmpty)
            #expect(idle.anchor == changes.anchor)
        }
    }

    @Test func changeFeedHidesOtherUsersChanges() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let start = try await mia.anchor()
            _ = try await owner.folder("Private")
            let changes = try await mia.changes(since: start)
            #expect(changes.items.isEmpty && changes.deletedIDs.isEmpty)
        }
    }

    @Test func compactedAnchorsAreGone() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            _ = try await client.folder("A")
            try await app.store.compactChanges(olderThan: -1)
            #expect(try await client.error(.GET, Endpoint.changes + "?since=0").error == .anchorExpired)
            #expect(try await client.status(.GET, Endpoint.changes + "?since=0") == .gone)
        }
    }

    @Test func longPollReturnsAsSoonAsSomethingChanges() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let anchor = try await client.anchor()
            async let waited: ChangesWaitResponse = client.send(.GET, Endpoint.changesWait + "?since=\(anchor)&timeout=10")
            try await Task.sleep(for: .milliseconds(200))
            _ = try await client.folder("New")
            let result = try await waited
            #expect(result.changed)
            #expect(result.anchor > anchor)
        }
    }
}
