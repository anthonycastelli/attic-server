import AtticAPI
@testable import AtticServer
import Crypto
import Fluent
import Foundation
import Testing
import VaporTesting

/// Who may do what, and requests made to break things.
struct SafetyTests {
    private static let hash = String(repeating: "a", count: 64)

    @Test func anImpossibleUploadSizeIsRefused() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            for size: Int64 in [.max, .max - 1, (1 << 50) + 1] {
                let request = CreateUploadRequest(parentID: client.root, name: "big.bin", size: size, sha256: Self.hash)
                #expect(try await client.error(.POST, Endpoint.uploads, body: request).error == .badRequest)
            }
        }
    }

    @Test func fileNamesCantAddHeaders() {
        let header = Web.contentDisposition("a\"b\\c\r\nSet-Cookie: x=1.txt")
        #expect(header.hasPrefix("attachment; filename=\"abcSet-Cookie: x=1.txt\";"))
        #expect(!header.unicodeScalars.contains { $0.value < 0x20 })
        #expect(SharePageController.safeName("a\r\nb/c.txt") == "ab-c.txt")
    }

    @Test func signInOnlyLeadsBackToAttic() {
        #expect(WebController.safeNext("/view/1?v=2") == "/view/1?v=2")
        for bad in ["//evil.example", "/\\evil.example", "/\t/evil.example", "/\n/evil.example", "https://evil.example"] {
            #expect(WebController.safeNext(bad) == "/browse")
        }
    }

    @Test func signingInComesBackToTheSameVersion() async throws {
        try await withTestApp { app in
            let id = UUID().uuidString
            try await app.testing().test(.GET, "download/\(id)?version=3") { res in
                #expect(res.headers.first(name: .location) == "/login?next=/download/\(id)%3Fversion%3D3")
            }
        }
    }

    @Test func aNumberTooBigForAnIntIsNotOne() {
        #expect(JSONValue.number(1e300).int == nil)
        #expect(JSONValue.number(.nan).int == nil)
        #expect(JSONValue.number(12.9).int == 12)
    }

    @Test func anAdminCantGetACodeForAnotherAdmin() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let admin = try await TestClient.member(app, username: "jordan")
            let other = try await TestClient.member(app, username: "casey")
            let member = try await TestClient.member(app, username: "riley")
            for id in [admin.tokens.user.id, other.tokens.user.id] {
                _ = try await owner.send(.PATCH, Endpoint.adminUser(id), body: AdminUpdateUserRequest(role: .admin), as: UserDTO.self)
            }
            func ask(_ client: TestClient, _ person: TestClient) async throws -> HTTPStatus {
                try await client.status(.POST, Endpoint.adminUser(person.tokens.user.id) + "/invite")
            }
            #expect(try await ask(admin, other) == .forbidden)
            #expect(try await ask(admin, owner) == .forbidden)
            #expect(try await ask(admin, member) == .ok)
            #expect(try await ask(owner, other) == .ok)
        }
    }

    @Test func partialAccessCantChangeTheAccount() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let user = try #require(try await UserRecord.find(owner.tokens.user.id, on: app.db))
            let limited = try await TestClient(app: app, tokens: app.accounts.issueTokens(
                for: user, deviceName: "Assistant", platform: .web, scopes: [.read, .write],
            ))
            #expect(try await limited.status(.GET, "api/v1/me") == .ok)
            #expect(try await limited.status(.DELETE, "api/v1/me/devices/\(owner.tokens.deviceID)") == .forbidden)
            #expect(try await limited.status(.POST, "api/v1/me/password",
                                             body: ChangePasswordRequest(currentPassword: "correct horse battery", newPassword: "something else entirely")) == .forbidden)
        }
    }

    @Test func aMembersLinksStopWhenTheyLeaveTheFolder() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            let mia = try await TestClient.member(app, username: "mia")
            let folder = try await owner.folder("Plans")
            let file = try await owner.upload(Data("x".utf8), name: "a.txt", in: folder.id)
            let info: SharingInfoDTO = try await owner.send(
                .POST, Endpoint.shareFolder(folder.id), body: ShareFolderRequest(username: "mia", role: .editor))
            let link: ShareLinkDTO = try await mia.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            let kept: ShareLinkDTO = try await owner.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            #expect(try await owner.status(.DELETE, Endpoint.spaceMember(try #require(info.spaceID), mia.tokens.user.id)) == .noContent)
            try await app.testing().test(.GET, "files/\(link.token)/download") { #expect($0.status == .gone) }
            try await app.testing().test(.GET, "files/\(kept.token)/download") { #expect($0.status == .ok) }
        }
    }

    @Test func aLinkCantLastANegativeTime() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("x".utf8), name: "a.txt")
            let request = CreateShareLinkRequest(kind: .public, expiresInDays: -5)
            #expect(try await client.error(.POST, Endpoint.itemLinks(file.id), body: request).error == .badRequest)
            var settings = ServerSettings()
            settings.maxLinkExpiryDays = 30
            #expect(LinkPreferences.capped(-5, settings: settings) == 30)
        }
    }

    @Test func aDownloadLimitHoldsWhenDownloadsStartTogether() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("hello".utf8), name: "a.txt")
            let link: ShareLinkDTO = try await client.send(
                .POST, Endpoint.itemLinks(file.id), body: CreateShareLinkRequest(kind: .public, maxDownloads: 2), expect: .created)
            let path = "files/\(link.token)/download"
            try await app.testing().test(.HEAD, path) { #expect($0.status == .ok) }
            let granted = try await withThrowingTaskGroup(of: Bool.self) { group in
                for _ in 0 ..< 8 {
                    group.addTask {
                        var ok = false
                        try await app.testing().test(.GET, path) { ok = $0.status == .ok }
                        return ok
                    }
                }
                return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
            #expect(granted == 2)
        }
    }

    @Test func passwordsGuessedAllAtOnceAreStillLimited() async throws {
        let limiter = RateLimiter(limit: 3, window: 60)
        let begun = await withTaskGroup(of: Bool.self) { group in
            for _ in 0 ..< 20 { group.addTask { (try? await limiter.begin("ip")) != nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(begun == 3)
        await limiter.succeed("ip")
        #expect(await !limiter.isLocked("ip"))
    }
}

/// Files that must survive: disks that go away, saves over SMB, and changes that collide.
struct DurabilityTests {
    private func home(_ app: Application) -> String { app.attic.usersPath + "/anthony" }

    private func reconcile(_ app: Application, settle: TimeInterval = 0) async throws -> Reconciler.Summary {
        try await Reconciler(store: app.store, logger: app.logger, settleInterval: settle).fullScan()
    }

    @Test func aMissingDiskDoesntEmptyTheIndex() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Docs")
            let file = try await client.upload(Data("x".utf8), name: "a.txt", in: folder.id)
            let away = app.attic.dataPath + "/away"
            try FileManager.default.moveItem(atPath: self.home(app), toPath: away)
            #expect(try await self.reconcile(app).deleted == 0)
            try FileManager.default.moveItem(atPath: away, toPath: self.home(app))
            #expect(try await self.reconcile(app).deleted == 0)
            #expect(try await client.download(file.id) == Data("x".utf8))
        }
    }

    @Test func aFileDeletedAndSavedAgainKeepsItsLink() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let file = try await client.upload(Data("one".utf8), name: "report.txt")
            let link: ShareLinkDTO = try await client.send(.POST, Endpoint.itemLinks(file.id), body: ShareTests.publicLink, expect: .created)
            let path = self.home(app) + "/report.txt"
            // Written under another name first, so it can't get the old file's inode.
            try Data("two, longer".utf8).write(to: URL(fileURLWithPath: self.home(app) + "/x.tmp"))
            try FileManager.default.removeItem(atPath: path)
            try FileManager.default.moveItem(atPath: self.home(app) + "/x.tmp", toPath: path)
            // Seen first while it's still being written, then once it's settled.
            #expect(try await self.reconcile(app, settle: 60).deleted == 0)
            let summary = try await self.reconcile(app)
            #expect(summary.deleted == 0 && summary.created == 0)
            #expect(try await client.download(file.id) == Data("two, longer".utf8))
            try await app.testing().test(.GET, "files/\(link.token)/download") { #expect($0.status == .ok) }
        }
    }

    @Test func aFileNotInTheIndexYetIsNeverReplaced() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let mine = try await client.upload(Data("mine".utf8), name: "mine.txt")
            let path = self.home(app) + "/new.txt"
            try Data("theirs".utf8).write(to: URL(fileURLWithPath: path))
            #expect(try await client.error(.PATCH, Endpoint.item(mine.id), body: UpdateItemRequest(name: "new.txt")).error == .nameTaken)
            let data = Data("upload".utf8)
            let session: UploadSessionDTO = try await client.send(.POST, Endpoint.uploads, body: CreateUploadRequest(
                parentID: client.root, name: "new.txt", size: Int64(data.count),
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()))
            _ = try await app.store.writeChunk(session.id, index: 0, data: ByteBuffer(data: data), for: client.tokens.user.id)
            #expect(try await client.error(.POST, Endpoint.commitUpload(session.id)).error == .nameTaken)
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("theirs".utf8))
        }
    }

    @Test func sendingTheSameFileAgainIsntAConflict() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let first = try await client.upload(Data("same".utf8), name: "a.txt")
            let again = try await client.upload(Data("same".utf8), name: "a.txt")
            #expect(first.id == again.id && first.contentVersion == again.contentVersion)
            let used = try #require(try await UserRecord.find(client.tokens.user.id, on: app.db)).usedBytes
            #expect(used == 4)
        }
    }

    @Test func emptyingAFolderFromTheTrashLeavesWhatWasDeletedBefore() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Docs")
            let early = try await client.upload(Data("early".utf8), name: "early.txt", in: folder.id)
            _ = try await client.status(.DELETE, Endpoint.item(early.id))
            _ = try await client.status(.DELETE, Endpoint.item(folder.id))
            let actor = Actor(userID: client.tokens.user.id, deviceName: "Test")
            try await app.store.emptyTrash(folder.id, by: actor)
            let trash: [TrashEntryDTO] = try await client.send(.GET, Endpoint.trash)
            #expect(trash.map(\.id) == [early.id])
            _ = try await app.store.restore(early.id, by: actor)
            #expect(try await client.download(early.id) == Data("early".utf8))
        }
    }

    @Test func anUnsharedFoldersTrashGoesBackToItsOwner() async throws {
        try await withTestApp { app in
            let owner = try await TestClient.owner(app)
            _ = try await TestClient.member(app, username: "mia")
            let folder = try await owner.folder("Plans")
            let gone = try await owner.upload(Data("gone".utf8), name: "gone.txt", in: folder.id)
            let info: SharingInfoDTO = try await owner.send(
                .POST, Endpoint.shareFolder(folder.id), body: ShareFolderRequest(username: "mia", role: .editor))
            _ = try await owner.status(.DELETE, Endpoint.item(gone.id))
            try await app.store.unshareAndTrash(spaceID: try #require(info.spaceID),
                                                by: Actor(userID: owner.tokens.user.id, deviceName: "Test"))
            let trash: [TrashEntryDTO] = try await owner.send(.GET, Endpoint.trash)
            #expect(Set(trash.map(\.id)) == [folder.id, gone.id])
        }
    }

    @Test func rewindGivesAReplacedFileItsNameBack() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            let folder = try await client.folder("Docs")
            let old = try await client.upload(Data("old".utf8), name: "plan.txt", in: folder.id)
            try await Task.sleep(for: .milliseconds(60))
            let then = Date()
            try await Task.sleep(for: .milliseconds(60))
            _ = try await client.status(.DELETE, Endpoint.item(old.id))
            try await client.upload(Data("new".utf8), name: "plan.txt", in: folder.id)
            let plan: RewindPlan = try await client.send(.POST, Endpoint.rewind(folder.id), body: RewindRequest(date: then, dryRun: false))
            #expect(plan.skipped.isEmpty)
            let children = try await client.children(folder.id)
            #expect(children.map(\.name) == ["plan.txt"] && children.map(\.id) == [old.id])
        }
    }

    @Test func theAnchorOutlivesCompactionAndOneFromTheFutureStartsOver() async throws {
        try await withTestApp { app in
            let client = try await TestClient.owner(app)
            _ = try await client.folder("A")
            let before = try await client.anchor()
            try await app.store.compactChanges(olderThan: -1)
            #expect(try await client.anchor() == before)
            #expect(try await client.changes(since: before).items.isEmpty)
            #expect(try await client.error(.GET, Endpoint.changes + "?since=\(before + 50)").error == .anchorExpired)
        }
    }

    @Test func settingsChangedTogetherAreAllKept() async throws {
        try await withTestApp { app in
            let settings = app.settings
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 20 { group.addTask { _ = try await settings.update { $0.trashDays += 1 } } }
                try await group.waitForAll()
            }
            #expect(try await settings.current().trashDays == ServerSettings().trashDays + 20)
        }
    }

    @Test func aDamagedIndexCanBeReplaced() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("attic-restore-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let config = AtticConfig(dataPath: root + "/data", systemPath: root + "/system", isTesting: true, watcherEnabled: false, helpersEnabled: false)
        try config.createDirectories()
        try Data("damaged".utf8).write(to: URL(fileURLWithPath: config.databasePath))
        try Data("log".utf8).write(to: URL(fileURLWithPath: config.databasePath + "-wal"))
        let backup = root + "/backup.sqlite"
        try Data("SQLite format 3\0good".utf8).write(to: URL(fileURLWithPath: backup))
        let kept = try RestoreCommand.replaceIndex(with: backup, config: config)
        #expect(FileManager.default.contents(atPath: config.databasePath) == FileManager.default.contents(atPath: backup))
        #expect(!FileManager.default.fileExists(atPath: config.databasePath + "-wal"))
        #expect(FileManager.default.contents(atPath: kept) == Data("damaged".utf8))
    }
}
