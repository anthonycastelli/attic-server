import AtticAPI
@testable import AtticServer
import Crypto
import Fluent
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import NIOCore
import Testing
import VaporTesting

/// What a Mac does when a project lands in its Attic folder: many small files at once, over
/// real connections, against an on-disk database as on a NAS.
struct ConcurrencyTests {
    @Test func manySmallUploadsAtOnceAllSucceed() async throws {
        try await withTestApp(databaseOnDisk: true) { app in
            let client = try await TestClient.owner(app)
            let folder: ItemDTO = try await client.send(
                .POST, Endpoint.items, body: CreateFolderRequest(parentID: client.root, name: "project"), expect: .created,
            )
            let port = Int.random(in: 20000..<40000)
            try await app.server.start(address: .hostname("127.0.0.1", port: port))
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let count = 300
            let failures = await withTaskGroup(of: String?.self) { group in
                for index in 0..<count {
                    group.addTask {
                        do {
                            try await Self.upload(Data("file \(index)".utf8), name: "file-\(index).txt", in: folder.id, client: client, base: base)
                            return nil
                        } catch {
                            return "\(index): \(error)"
                        }
                    }
                }
                var failures: [String] = []
                for await failure in group { if let failure { failures.append(failure) } }
                return failures
            }
            await app.server.shutdown()
            #expect(failures.isEmpty, "\(failures.count) failed: \(failures.prefix(3))")
            #expect(try await client.children(folder.id).count == count)
            // Added up per upload, the space used matches a full recount.
            let ownerID = try #require(try await UserRecord.query(on: app.db).first()?.requireID())
            let added = try #require(try await UserRecord.find(ownerID, on: app.db)).usedBytes
            #expect(added > 0)
            #expect(try await app.store.recomputeUsage(ownerID: ownerID, on: app.db) == added)
        }
    }

    /// git's pattern: nested folders, new files, edits, write-then-rename and deletes, all at once.
    @Test func mixedProjectWorkAtOnceNeverFailsOnTheServer() async throws {
        try await withTestApp(databaseOnDisk: true) { app in
            let client = try await TestClient.owner(app)
            let port = Int.random(in: 20000..<40000)
            try await app.server.start(address: .hostname("127.0.0.1", port: port))
            let base = URL(string: "http://127.0.0.1:\(port)")!
            let decoder = AtticJSON.makeDecoder()
            let encoder = AtticJSON.makeEncoder()
            let failures = await withTaskGroup(of: [String].self) { group in
                for worker in 0..<24 {
                    group.addTask {
                        var failures: [String] = []
                        do {
                            let folder = try decoder.decode(ItemDTO.self, from: try await Self.send(
                                "POST", Endpoint.items, body: encoder.encode(CreateFolderRequest(parentID: client.root, name: "dir-\(worker)")),
                                json: true, client: client, base: base,
                            ))
                            let sub = try decoder.decode(ItemDTO.self, from: try await Self.send(
                                "POST", Endpoint.items, body: encoder.encode(CreateFolderRequest(parentID: folder.id, name: "objects")),
                                json: true, client: client, base: base,
                            ))
                            for step in 0..<15 {
                                do {
                                    let item = try await Self.upload(Data("v\(step)".utf8), name: "tmp-\(step)", in: sub.id, client: client, base: base)
                                    // Rename onto a stable name, as git does with index.lock → index.
                                    var rename = UpdateItemRequest(baseMetadataVersion: item.metadataVersion)
                                    rename.name = "final-\(step)"
                                    let renamed = try decoder.decode(ItemDTO.self, from: try await Self.send(
                                        "PATCH", Endpoint.item(item.id), body: encoder.encode(rename), json: true, client: client, base: base,
                                    ))
                                    _ = try await Self.upload(Data("v\(step) edited".utf8), replacing: renamed, client: client, base: base)
                                    if step % 3 == 0 {
                                        _ = try await Self.send("DELETE", Endpoint.item(renamed.id), body: nil, json: false, client: client, base: base)
                                    }
                                } catch let error as Failed where error.status >= 500 {
                                    failures.append("worker \(worker) step \(step): \(error)")
                                }
                            }
                        } catch {
                            failures.append("worker \(worker): \(error)")
                        }
                        return failures
                    }
                }
                var all: [String] = []
                for await failures in group { all += failures }
                return all
            }
            await app.server.shutdown()
            #expect(failures.isEmpty, "\(failures.count) failed: \(failures.prefix(3))")
        }
    }

    /// A long write (a big folder scan on a slow disk) mustn't hold up reads: with the index
    /// on one connection, downloads waited behind it and failed after 10 seconds.
    @Test func readsCarryOnWhileALongWriteHoldsTheIndex() async throws {
        try await withTestApp(databaseOnDisk: true) { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("hello".utf8), name: "readme.txt")
            let port = Int.random(in: 20000..<40000)
            try await app.server.start(address: .hostname("127.0.0.1", port: port))
            let base = URL(string: "http://127.0.0.1:\(port)")!
            // Held long enough that a busy CI machine finishes the reads well inside it;
            // the check is the order, not a time limit.
            let writer = Task {
                try await app.store.exclusive {
                    try await app.store.backgroundDatabase.writeTransaction { _ in
                        try await Task.sleep(for: .seconds(8))
                        return Date()
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            var failure: (any Error)?
            do {
                for _ in 0..<10 {
                    _ = try await Self.send("GET", Endpoint.item(file.id), body: nil, json: false, client: client, base: base)
                    _ = try await Self.send("GET", Endpoint.content(file.id), body: nil, json: false, client: client, base: base)
                }
            } catch {
                failure = error
            }
            let readsDone = Date()
            let written = await writer.result
            await app.server.shutdown()
            #expect(failure == nil, "\(String(describing: failure))")
            let writeDone = try written.get()
            #expect(readsDone < writeDone, "Reads waited for the write to finish")
        }
    }

    /// The live failure: requests that write in passing (the minutely "last seen", an
    /// upload's session row) waited for SQLite's write lock while a scan or nightly job held
    /// it. Waiting there holds a pooled connection, SQLiteNIO spins until the lock frees, and
    /// every request queued for that connection failed with a 500 after 10 seconds.
    @Test func requestWritesDuringALongBackgroundWriteDontHoldUpReads() async throws {
        try await withTestApp(databaseOnDisk: true) { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("hello".utf8), name: "readme.txt")
            let port = Int.random(in: 20000..<40000)
            try await app.server.start(address: .hostname("127.0.0.1", port: port))
            let base = URL(string: "http://127.0.0.1:\(port)")!
            // "Last seen" is a minute old, so the next request writes it.
            try await DeviceRecord.query(on: app.db).set(\.$lastSeenAt, to: nil).update()
            let writer = Task {
                try await app.store.exclusive {
                    try await app.store.backgroundDatabase.writeTransaction { _ in
                        try await Task.sleep(for: .seconds(8))
                        return Date()
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            // An upload starts meanwhile: it has to wait for the write, but only it.
            let upload = Task {
                try await Self.upload(Data("new".utf8), name: "new.txt", in: client.root, client: client, base: base)
            }
            try await Task.sleep(for: .milliseconds(200))
            var failure: (any Error)?
            do {
                for _ in 0..<10 {
                    _ = try await Self.send("GET", Endpoint.item(file.id), body: nil, json: false, client: client, base: base)
                    _ = try await Self.send("GET", Endpoint.children(client.root), body: nil, json: false, client: client, base: base)
                    _ = try await Self.send("GET", Endpoint.content(file.id), body: nil, json: false, client: client, base: base)
                }
            } catch {
                failure = error
            }
            let readsDone = Date()
            let written = await writer.result
            let uploaded = await upload.result
            await app.server.shutdown()
            #expect(failure == nil, "\(String(describing: failure))")
            let writeDone = try written.get()
            #expect(readsDone < writeDone, "Reads waited for the write to finish")
            // The upload still went through once the write finished.
            #expect(try uploaded.get().name == "new.txt")
        }
    }

    struct Failed: Error, CustomStringConvertible {
        var status = 0
        var description: String
    }

    @discardableResult
    static func upload(_ data: Data, name: String? = nil, in parent: UUID? = nil, replacing item: ItemDTO? = nil, client: TestClient, base: URL)
        async throws -> ItemDTO
    {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let create = CreateUploadRequest(
            itemID: item?.id, parentID: parent, name: name, size: Int64(data.count), sha256: hash, baseContentVersion: item?.contentVersion,
        )
        let session = try AtticJSON.makeDecoder().decode(
            UploadSessionDTO.self,
            from: try await self.send("POST", Endpoint.uploads, body: AtticJSON.makeEncoder().encode(create), json: true, client: client, base: base),
        )
        _ = try await self.send("PUT", Endpoint.uploadChunk(session.id, 0), body: data, json: false, client: client, base: base)
        return try AtticJSON.makeDecoder().decode(ItemDTO.self, from: try await self.send(
            "POST", Endpoint.commitUpload(session.id), body: nil, json: false, client: client, base: base,
        ))
    }

    static func send(_ method: String, _ path: String, body: Data?, json: Bool, client: TestClient, base: URL) async throws -> Data {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(client.tokens.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(json ? "application/json" : "application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status < 300 else { throw Failed(status: status, description: "\(method) \(path) \(status) \(String(decoding: data, as: UTF8.self))") }
        return data
    }
}
