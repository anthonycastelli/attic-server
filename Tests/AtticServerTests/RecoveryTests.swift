import AtticAPI
@testable import AtticServer
import Foundation
import Testing
import VaporTesting

struct RecoveryTests {
    /// A moment between two steps of a test, with room either side for the clock.
    private func moment() async throws -> Date {
        try await Task.sleep(for: .milliseconds(60))
        let date = Date()
        try await Task.sleep(for: .milliseconds(60))
        return date
    }

    @Test func aFolderListsWhatWasDeletedFromIt() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let other = try await client.folder("Other")
            let gone = try await client.upload(Data("a".utf8), name: "gone.txt", in: docs.id)
            let elsewhere = try await client.upload(Data("b".utf8), name: "elsewhere.txt", in: other.id)
            _ = try await client.status(.DELETE, Endpoint.item(gone.id))
            _ = try await client.status(.DELETE, Endpoint.item(elsewhere.id))

            let deleted: [TrashEntryDTO] = try await client.send(.GET, Endpoint.deletedItems(docs.id))
            #expect(deleted.map(\.id) == [gone.id])
            #expect(deleted.first?.originalParentID == docs.id)
        }
    }

    @Test func rewindBringsBackDeletedRevertsEditsAndTrashesWhatsNew() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let notes = try await client.upload(Data("first draft".utf8), name: "notes.txt", in: docs.id)
            let taxes = try await client.folder("Taxes", in: docs.id)
            let receipt = try await client.upload(Data("receipt".utf8), name: "receipt.pdf", in: taxes.id)

            let then = try await self.moment()

            _ = try await client.upload(Data("ransomware!".utf8), replacing: notes)
            _ = try await client.status(.DELETE, Endpoint.item(taxes.id))
            let added = try await client.upload(Data("new".utf8), name: "README-PAY-US.txt", in: docs.id)

            let preview: RewindPlan = try await client.send(.POST, Endpoint.rewind(docs.id), body: RewindRequest(date: then, dryRun: true))
            #expect(!preview.applied)
            #expect(preview.restored.map(\.path) == ["Taxes"])
            #expect(preview.reverted.map(\.path) == ["notes.txt"])
            #expect(preview.removed.map(\.path) == ["README-PAY-US.txt"])
            #expect(preview.skipped.isEmpty)
            // A dry run changes nothing.
            #expect(try await client.download(notes.id) == Data("ransomware!".utf8))

            let done: RewindPlan = try await client.send(.POST, Endpoint.rewind(docs.id), body: RewindRequest(date: then, dryRun: false))
            #expect(done.applied)
            #expect(done.skipped.isEmpty)
            #expect(try await client.download(notes.id) == Data("first draft".utf8))
            #expect(try await client.download(receipt.id) == Data("receipt".utf8))
            #expect(try await client.status(.GET, Endpoint.item(added.id)) == .notFound)
            let trash: [TrashEntryDTO] = try await client.send(.GET, Endpoint.trash)
            #expect(trash.map(\.id) == [added.id])
            // Today's content of the edited file is kept as a version.
            let versions: [VersionDTO] = try await client.send(.GET, Endpoint.versions(notes.id))
            #expect(versions.count == 2)
        }
    }

    @Test func rewindToNowChangesNothingAndFutureIsRefused() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            _ = try await client.upload(Data("a".utf8), name: "a.txt", in: docs.id)
            let now = try await self.moment()
            let plan: RewindPlan = try await client.send(.POST, Endpoint.rewind(docs.id), body: RewindRequest(date: now, dryRun: true))
            #expect(plan.isEmpty)
            let error = try await client.error(.POST, Endpoint.rewind(docs.id), body: RewindRequest(date: Date().addingTimeInterval(3600), dryRun: true))
            #expect(error.error == .badRequest)
        }
    }

    @Test func searchFindsWordsInsideFiles() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let docs = try await client.folder("Documents")
            let file = try await client.upload(
                Data("Meeting notes: the plumber is booked for Thursday morning.".utf8), name: "notes.txt", in: docs.id,
            )
            _ = try await client.upload(Data("nothing here".utf8), name: "other.txt", in: docs.id)
            try await app.contentIndexer.indexBatch()

            let results: [ItemDTO] = try await client.send(.GET, Endpoint.search + "?q=plumb")
            #expect(results.map(\.id) == [file.id])
            #expect(results.first?.snippet?.contains("plumber") == true)

            // A new version is read again, and the old words stop matching.
            _ = try await client.upload(Data("Now about the electrician.".utf8), replacing: results[0])
            try await app.contentIndexer.indexBatch()
            let stale: [ItemDTO] = try await client.send(.GET, Endpoint.search + "?q=plumber")
            #expect(stale.isEmpty)
            let fresh: [ItemDTO] = try await client.send(.GET, Endpoint.search + "?q=electrician")
            #expect(fresh.map(\.id) == [file.id])

            // Trashed files don't show up.
            _ = try await client.status(.DELETE, Endpoint.item(file.id))
            let trashed: [ItemDTO] = try await client.send(.GET, Endpoint.search + "?q=electrician")
            #expect(trashed.isEmpty)
        }
    }

    @Test func searchTextCantInjectFullTextSyntax() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            _ = try await client.upload(Data("plain words".utf8), name: "a.txt")
            try await app.contentIndexer.indexBatch()
            for query in ["\"", "plain OR", "NEAR(plain", "*", "words\" OR \"x", "-plain", "plain:words"] {
                let encoded = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                #expect(try await client.status(.GET, Endpoint.search + "?q=" + encoded) == .ok)
            }
        }
    }

    @Test func extractorReadsMarkupAndSkipsBinary() {
        #expect(TextExtractor.collapse(TextExtractor.stripMarkup("<w:t>Hello</w:t><w:t>world &amp; more</w:t>")) == "Hello world & more")
        #expect(TextExtractor.canRead("report.docx"))
        #expect(TextExtractor.canRead("scan.HEIC"))
        #expect(!TextExtractor.canRead("movie.mov"))
        #expect(TextExtractor.keepWords("~ ., ;\nTotal due 42\n|||") == "Total due 42")
    }

    @Test func thumbnailsAreRefusedForFilesWithNoPicture() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("text".utf8), name: "a.txt")
            #expect(try await client.status(.GET, Endpoint.thumbnail(file.id)) == .notFound)
            #expect(!Thumbnails.canDraw("a.txt"))
            #expect(!Thumbnails.canDraw("logo.svg"))
            #expect(Thumbnails.canDraw("IMG_0001.HEIC"))
            #expect(Thumbnails.canDraw("clip.mov"))
        }
    }
}
