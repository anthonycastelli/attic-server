import AtticAPI
@testable import AtticServer
import FluentSQLiteDriver
import Foundation
import Testing
import VaporTesting

/// Moving to another NAS: the sealed move file, the read-only mode while moving, and a
/// restore that refuses anything wrong, partial or not yet copied.
struct MoveTests {
    static let passphrase = "correct horse battery staple"

    /// A server with an owner, a folder, two files and an older version of one of them.
    func seed(_ app: Application) async throws -> TestClient {
        let owner = try await TestClient.owner(app)
        let folder = try await owner.folder("Photos")
        let first = try await owner.upload(Data("first draft".utf8), name: "notes.txt")
        try await owner.upload(Data("second draft, longer".utf8), replacing: first)
        try await owner.upload(Data(repeating: 7, count: 4096), name: "beach.raw", in: folder.id)
        return owner
    }

    /// Where a second NAS would keep things.
    func newNAS() throws -> AtticConfig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("attic-move-\(UUID().uuidString)").path
        let config = AtticConfig(dataPath: root + "/data", systemPath: root + "/system", isTesting: true, watcherEnabled: false, helpersEnabled: false)
        try config.createDirectories()
        return config
    }

    /// Copies the files the way a tool that drops extended attributes would.
    func copyFiles(from old: AtticConfig, to new: AtticConfig, keepIDs: Bool = false) throws {
        for folder in ["users", "shared", ".attic/versions"] {
            let source = old.dataPath + "/" + folder
            let target = new.dataPath + "/" + folder
            try? FileManager.default.removeItem(atPath: target)
            try FileManager.default.copyItem(atPath: source, toPath: target)
            if !keepIDs { Self.stripIDs(under: target) }
        }
    }

    static func stripIDs(under root: String) {
        var paths = [root]
        if let walker = FileManager.default.enumerator(atPath: root) {
            while let relative = walker.nextObject() as? String { paths.append(root + "/" + relative) }
        }
        for path in paths { DiskIO.removeID(at: path) }
    }

    @Test func aMoveFileRestoresOnANewNASAndGivesFilesTheirIDsBack() async throws {
        try await withTestApp { app in
            let owner = try await self.seed(app)
            let state = try await MoveExport.prepare(app, passphrase: Self.passphrase, cheapKey: true)
            #expect(app.moveMode.isMoving)
            #expect(state.bundlePath.hasPrefix(app.attic.dataPath + "/.attic/move/"))
            #expect(FileManager.default.fileExists(atPath: state.bundlePath))

            // The header tells which server without the passphrase; nothing secret is plain.
            let header = try MoveBundle.readHeader(at: state.bundlePath)
            #expect(header.serverName == "Attic")
            let raw = try Data(contentsOf: URL(fileURLWithPath: state.bundlePath))
            #expect(raw.range(of: Data(app.identity.signingKey.utf8)) == nil)
            #expect(raw.range(of: Data("SQLite format 3".utf8)) == nil)

            let new = try self.newNAS()
            defer { try? FileManager.default.removeItem(atPath: (new.dataPath as NSString).deletingLastPathComponent) }
            try self.copyFiles(from: app.attic, to: new)
            // The fresh install's own index and keys, which the restore replaces.
            try Data("fresh index".utf8).write(to: URL(fileURLWithPath: new.databasePath))
            try Data("fresh keys".utf8).write(to: URL(fileURLWithPath: new.identityPath))

            let known = try await MoveRestore.knownMigrations(app)
            let outcome = try await MoveRestore.stage(
                MoveRestore.Request(bundlePath: state.bundlePath, passphrase: Self.passphrase, lanURL: "http://newnas.local:8080"),
                config: new, knownMigrations: known, logger: app.logger,
            )
            #expect(outcome.manifest.serverID == app.identity.serverID)
            #expect(outcome.manifest.counts.files == 2)
            #expect(outcome.manifest.counts.versions == 1)
            #expect(outcome.report.missing == 0)
            #expect(outcome.report.checked > 3)
            #expect(outcome.report.stamped == outcome.report.checked)
            #expect(outcome.report.versionsMissing == 0)

            try MoveRestore.applyPending(config: new, logger: app.logger)
            let identity = try JSONDecoder().decode(ServerIdentity.self, from: Data(contentsOf: URL(fileURLWithPath: new.identityPath)))
            #expect(identity.serverID == app.identity.serverID)
            #expect(identity.signingKey == app.identity.signingKey)
            #expect(identity.encryptionKey == app.identity.encryptionKey)
            #expect(RestoreCommand.looksLikeSQLite(new.databasePath))
            #expect(!FileManager.default.fileExists(atPath: MoveRestore.pendingFolder(new)))
            #expect(FileManager.default.fileExists(atPath: MoveRestore.repairFlag(new)))
            // What the restore replaced is kept, not deleted.
            let kept = try FileManager.default.contentsOfDirectory(atPath: MoveRestore.moveFolder(new)).filter { $0.hasPrefix("replaced-") }
            #expect(kept.count == 1)
            let keptIndex = MoveRestore.moveFolder(new) + "/" + kept[0] + "/attic.sqlite"
            #expect(try String(contentsOfFile: keptIndex, encoding: .utf8) == "fresh index")

            // The restored index matches the files on the new NAS, and has the owner.
            let connection = try await SQLiteConnection.open(storage: .file(path: new.databasePath)).get()
            let people = try await connection.sql().raw("SELECT username FROM users").all().map { try $0.decode(column: "username", as: String.self) }
            let check = try await FileIdentityCheck(config: new, db: connection.sql()).run(repair: false)
            try await connection.close()
            #expect(people == ["anthony"])
            #expect(check.missing == 0)
            _ = owner
        }
    }

    @Test func aRepairWritesBackIDsACopyDropped() async throws {
        try await withTestApp { app in
            let owner = try await self.seed(app)
            let file = try #require(try await owner.children().first { $0.name == "notes.txt" })
            let path = app.attic.usersPath + "/anthony/notes.txt"
            #expect(DiskIO.readID(path) == file.id)
            Self.stripIDs(under: app.attic.usersPath)
            #expect(DiskIO.readID(path) == nil)

            let looked = try await MoveRestore.checkFiles(app, repair: false)
            #expect(looked.stamped == looked.checked)
            #expect(DiskIO.readID(path) == nil)

            let repaired = try await MoveRestore.checkFiles(app, repair: true)
            #expect(repaired.missing == 0)
            #expect(DiskIO.readID(path) == file.id)
            let again = try await MoveRestore.checkFiles(app, repair: false)
            #expect(again.matched == again.checked)

            // The reconciler then sees the same items, not new ones.
            _ = try await app.reconciler.scan(folders: [app.attic.usersPath + "/anthony"], recursive: true)
            #expect(try await owner.children().first { $0.name == "notes.txt" }?.id == file.id)
        }
    }

    @Test func aRestoreRefusesAWrongDamagedPartialOrNewerFile() async throws {
        try await withTestApp { app in
            _ = try await self.seed(app)
            let state = try await MoveExport.prepare(app, passphrase: Self.passphrase, cheapKey: true)
            let new = try self.newNAS()
            defer { try? FileManager.default.removeItem(atPath: (new.dataPath as NSString).deletingLastPathComponent) }
            let known = try await MoveRestore.knownMigrations(app)
            func stage(_ path: String, passphrase: String = Self.passphrase, migrations: Set<String>? = nil, acceptMissing: Bool = false) async -> String? {
                do {
                    _ = try await MoveRestore.stage(
                        MoveRestore.Request(bundlePath: path, passphrase: passphrase, acceptMissing: acceptMissing),
                        config: new, knownMigrations: migrations ?? known, logger: app.logger,
                    )
                    return nil
                } catch {
                    #expect(!FileManager.default.fileExists(atPath: MoveRestore.pendingFolder(new)))
                    return "\(error)"
                }
            }

            // Nothing copied yet.
            #expect(await stage(state.bundlePath)?.contains("Copy the files from the old NAS first") == true)
            try self.copyFiles(from: app.attic, to: new)

            #expect(await stage(state.bundlePath, passphrase: "not the passphrase") == MoveError.wrongPassphrase.description)

            let bytes = try Data(contentsOf: URL(fileURLWithPath: state.bundlePath))
            let cut = new.dataPath + "/cut.atticmove"
            try bytes.prefix(bytes.count - 40).write(to: URL(fileURLWithPath: cut))
            #expect(await stage(cut)?.contains("cut short") == true)

            let lastChunkDropped = new.dataPath + "/short.atticmove"
            try bytes.prefix(bytes.count - 1).write(to: URL(fileURLWithPath: lastChunkDropped))
            #expect(await stage(lastChunkDropped) != nil)

            var edited = bytes
            let at = MoveBundle.magic.count + 20
            edited[at] ^= 0x01
            let tampered = new.dataPath + "/edited.atticmove"
            try edited.write(to: URL(fileURLWithPath: tampered))
            #expect(await stage(tampered) != nil)

            var flipped = bytes
            flipped[bytes.count - 30] ^= 0x01
            let damaged = new.dataPath + "/damaged.atticmove"
            try flipped.write(to: URL(fileURLWithPath: damaged))
            #expect(await stage(damaged)?.contains("damaged") == true)

            // From a newer Attic: a migration this one doesn't know.
            var older = known
            older.remove(older.first!)
            #expect(await stage(state.bundlePath, migrations: older)?.contains("Upgrade Attic on this NAS first") == true)

            // A file that didn't make it across: refused unless the admin accepts it.
            try FileManager.default.removeItem(atPath: new.usersPath + "/anthony/Photos/beach.raw")
            do {
                _ = try await MoveRestore.stage(
                    MoveRestore.Request(bundlePath: state.bundlePath, passphrase: Self.passphrase),
                    config: new, knownMigrations: known, logger: app.logger,
                )
                Issue.record("A partial copy should be refused")
            } catch let MoveRestore.Failure.filesMissing(_, report) {
                #expect(report.missing == 1)
                #expect(report.missingExamples.first?.hasSuffix("Photos/beach.raw") == true)
            }
            #expect(await stage(state.bundlePath, acceptMissing: true) == nil)
            #expect(FileManager.default.fileExists(atPath: MoveRestore.pendingFolder(new) + "/attic.sqlite"))
        }
    }

    @Test func movingMakesAtticReadOnlyUntilCancelled() async throws {
        try await withTestApp { app in
            let owner = try await self.seed(app)
            let state = try await MoveExport.prepare(app, passphrase: Self.passphrase, cheapKey: true)

            #expect(try await owner.status(.POST, Endpoint.items, body: CreateFolderRequest(parentID: owner.root, name: "Later")) == .serviceUnavailable)
            #expect(try await owner.children().count == 2)
            // Token refresh waits too, so the device keeps the token the move file knows.
            #expect(try await owner.status(.POST, Endpoint.refresh, body: RefreshRequest(refreshToken: owner.tokens.refreshToken)) == .serviceUnavailable)

            // A restart keeps it read-only.
            app.moveMode.end()
            try await MoveExport.restore(app)
            #expect(app.moveMode.state?.bundlePath == state.bundlePath)

            try await MoveExport.cancel(app)
            #expect(!app.moveMode.isMoving)
            #expect(!FileManager.default.fileExists(atPath: state.bundlePath))
            #expect(try await owner.status(.POST, Endpoint.items, body: CreateFolderRequest(parentID: owner.root, name: "Later")) != .serviceUnavailable)
            #expect(try await owner.children().contains { $0.name == "Later" })
            try await MoveExport.restore(app)
            #expect(!app.moveMode.isMoving)
        }
    }

    @Test func theAdminPageMakesAndCancelsAMove() async throws {
        try await withTestApp { app in
            _ = try await self.seed(app)
            try await app.settings.update {
                $0.lanURL = "http://intersect.local:8080"
                $0.setupComplete = true
            }
            let admin = try await AdminWeb.signIn(app)
            var page = try await admin.get("move")
            #expect(page.status == .ok)
            #expect(page["isMoving"] as? Bool == false)
            #expect((page["homeAddress"] as? String)?.contains("intersect.local") == true)
            #expect(page["minimumLength"] as? Int == MoveBundle.minimumPassphraseLength)

            #expect(try await admin.send(.POST, "move", ["passphrase": "short", "confirm": "short"]).status == .badRequest)
            #expect(try await admin.send(.POST, "move", ["passphrase": Self.passphrase, "confirm": Self.passphrase + "!"]).status == .badRequest)
            #expect(!app.moveMode.isMoving)

            page = try await admin.send(.POST, "move", ["passphrase": Self.passphrase, "confirm": Self.passphrase])
            #expect(page.status == .ok)
            #expect(page["isMoving"] as? Bool == true)
            #expect(page["bundleName"] != nil)
            #expect(!page.text.contains(Self.passphrase))
            #expect(app.moveMode.isMoving)
            // The file itself downloads from the server, not through the app's JSON.
            try await app.testing().test(.GET, "server/move/file", headers: WebTests().cookieHeaders(admin.cookie)) { res in
                #expect(res.status == .ok)
                #expect(res.headers.first(name: .contentDisposition)?.hasPrefix("attachment") == true)
                #expect(res.body.readableBytes > 1000)
            }
            // Checking files mid-move only looks.
            let checked = try await admin.send(.POST, "move/check")
            #expect(checked.status == .ok)
            #expect(checked.object("check")["checked"] != nil)

            page = try await admin.send(.POST, "move/cancel")
            #expect(page["isMoving"] as? Bool == false)
            #expect(!app.moveMode.isMoving)
            try await app.testing().test(.GET, "server/move/file", headers: WebTests().cookieHeaders(admin.cookie)) { res in
                #expect(res.status == .notFound)
            }
        }
    }

    @Test func onlyAdminsMoveTheServer() async throws {
        try await withTestApp { app in
            _ = try await self.seed(app)
            _ = try await TestClient.member(app, username: "riley")
            let member = try await AdminWeb.signIn(app, username: "riley", password: "another good password")
            #expect(try await member.get("move").status == .forbidden)
            #expect(try await member.send(.POST, "move", ["passphrase": Self.passphrase, "confirm": Self.passphrase]).status == .forbidden)
            #expect(!app.moveMode.isMoving)
        }
    }

    @Test func theSetupPageRestoresAMoveFileOnAFreshInstall() async throws {
        try await withTestApp { old in
            _ = try await self.seed(old)
            let state = try await MoveExport.prepare(old, passphrase: Self.passphrase, cheapKey: true)

            let config = try self.newNAS()
            defer { try? FileManager.default.removeItem(atPath: (config.dataPath as NSString).deletingLastPathComponent) }
            try self.copyFiles(from: old.attic, to: config)
            try FileManager.default.createDirectory(atPath: MoveExport.folder(config), withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: state.bundlePath, toPath: MoveExport.folder(config) + "/" + (state.bundlePath as NSString).lastPathComponent)

            let app = try await Application.make(.testing)
            do {
                try await configure(app, config: config)
                // "Unlock and restore" goes straight to the restore page.
                let token = await app.setupToken.issue()
                let unlocked = try await SetupTests.call(app, .POST, "unlock", body: ["token": token, "name": "New NAS", "restore": true])
                #expect(unlocked.next == "/setup/restore")
                let cookie = unlocked.cookie?.string ?? ""
                let page = try await SetupTests.call(app, .GET, "restore", cookie: cookie)
                #expect(page.status == .ok)
                #expect(page.json["heading"] as? String == "Restore from another NAS")
                let bundles = page["restore"]["bundles"] as? [[String: Any]] ?? []
                let bundlePath = bundles.first?["path"] as? String ?? ""
                #expect(page["restore"]["selected"] as? String == bundlePath)
                #expect(bundlePath.hasSuffix(".atticmove"))
                let setup = SetupTests()
                let form: [String: Any] = ["bundle": bundlePath, "passphrase": Self.passphrase, "localName": "newnas.local"]
                let notStopped = try await setup.post(app, "restore", cookie: cookie, form)
                #expect(notStopped.0 == .badRequest)
                #expect(notStopped.2.contains("Stop Attic on the old NAS first"))
                // The page comes back with the reason, without the passphrase.
                #expect(!notStopped.2.contains(Self.passphrase))
                var wrong = form
                wrong["passphrase"] = "something else entirely"
                wrong["stopped"] = true
                let refused = try await setup.post(app, "restore", cookie: cookie, wrong)
                #expect(refused.0 == .badRequest)
                #expect(refused.2.contains("passphrase doesn"))
                var elsewhere = form
                elsewhere["bundle"] = "/etc/passwd"
                elsewhere["stopped"] = true
                #expect(try await setup.post(app, "restore", cookie: cookie, elsewhere).0 == .badRequest)
                // Without the setup cookie, nothing is restored.
                var good = form
                good["stopped"] = true
                #expect(try await SetupTests.call(app, .POST, "restore", body: good).status == .unauthorized)

                let restored = try await SetupTests.call(app, .POST, "restore", cookie: cookie, body: good)
                #expect(restored.status == .ok, "\(restored.body.prefix(2000))")
                #expect(restored["restore"]["done"] as? Bool == true)
                #expect((restored["restore"]["check"] as? [String: Any])?["found"] is Int)
                #expect(FileManager.default.fileExists(atPath: MoveRestore.pendingFolder(config) + "/attic.sqlite"))
                let note = try MoveBundle.decoder.decode(
                    MoveRestore.Restored.self, from: Data(contentsOf: URL(fileURLWithPath: MoveRestore.pendingFolder(config) + "/restore.json")),
                )
                #expect(note.lanURL?.hasPrefix("http://newnas.local") == true)
            } catch {
                try await app.asyncShutdown()
                throw error
            }
            try await app.asyncShutdown()
        }
    }

    @Test func theFileFormatSurvivesSeveralChunksAndRejectsOddNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attic-bundle-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var big = Data(count: MoveBundle.chunkSize * 2 + 123)
        for index in big.indices { big[index] = UInt8(truncatingIfNeeded: index &* 31) }
        try big.write(to: URL(fileURLWithPath: folder + "/big"))
        try Data("{}".utf8).write(to: URL(fileURLWithPath: folder + "/small"))
        let header = MoveBundle.Header(serverName: "Home", createdAt: Date(), atticVersion: "test", kdf: .fresh(cheap: true))
        let manifest = MoveBundle.Manifest(
            serverID: UUID(), serverName: "Home", atticVersion: "test", createdAt: Date(), migrations: [], counts: .init(),
            homeNetworkMode: "attic-local", entries: [],
        )
        let path = folder + "/test.atticmove"
        try MoveBundle.write(to: path, passphrase: Self.passphrase, header: header, manifest: manifest,
                             files: [("attic.sqlite", folder + "/big"), ("helpers/tailscale/state", folder + "/small")])
        let (_, read) = try MoveBundle.extract(path, passphrase: Self.passphrase, into: folder + "/out")
        #expect(read.entries.map(\.name) == ["attic.sqlite", "helpers/tailscale/state"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: folder + "/out/attic.sqlite")) == big)

        #expect(throws: MoveError.self) {
            try MoveBundle.write(to: folder + "/bad.atticmove", passphrase: Self.passphrase, header: header, manifest: manifest,
                                 files: [("helpers/../../etc/passwd", folder + "/small")])
        }
        // The real key settings work within scrypt's memory limit.
        _ = try MoveBundle.KDFParameters.fresh().key(for: Self.passphrase)

        #expect(throws: MoveError.self) {
            try MoveBundle.write(to: folder + "/weak.atticmove", passphrase: "short", header: header, manifest: manifest, files: [])
        }
    }
}
