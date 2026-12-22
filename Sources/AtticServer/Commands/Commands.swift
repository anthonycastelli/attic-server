import AtticAPI
import Fluent
import FluentSQLiteDriver
import Foundation
import Vapor

/// `attic doctor`, `attic backup`, `attic restore` and `attic setup reset`, run with
/// `docker exec attic attic <command>` (or `docker compose run --rm` for restore).
enum Commands {
    static func register(on app: Application) {
        app.asyncCommands.use(DoctorCommand(), as: "doctor")
        app.asyncCommands.use(BackupCommand(), as: "backup")
        app.asyncCommands.use(RestoreCommand(), as: "restore")
        app.asyncCommands.use(SetupCommand(), as: "setup")
        app.asyncCommands.use(MoveCommand(), as: "move")
    }
}

/// Checks the things that most often go wrong and says how to fix each.
struct DoctorCommand: AsyncCommand {
    struct Signature: CommandSignature {}

    var help: String { "Checks the data folder, the index, settings and helpers." }

    func run(using context: CommandContext, signature _: Signature) async throws {
        let app = context.application
        let console = context.console
        var problems = 0

        func line(_ ok: Bool?, _ title: String, _ detail: String) {
            let mark = ok == true ? "✓" : ok == false ? "✗" : "!"
            console.output("\(mark) \(title)".consoleText(ok == true ? .success : ok == false ? .error : .warning), newLine: false)
            console.print("  \(detail)")
            if ok == false { problems += 1 }
        }

        console.print("Attic \(app.attic.version) — \(SystemCheck.platformName())")
        let report = await SystemCheck.run(config: app.attic, helpers: app.helpers.states())
        for check in report.checks {
            line(check.status == .pass ? true : check.status == .fail ? false : nil, check.title, check.meta)
            if check.status != .pass { console.print("    \(check.detail)") }
            if let fix = check.fix { console.print("    Fix: \(fix)") }
        }

        if let sql = app.db as? any SQLDatabase {
            let rows = try await sql.raw("PRAGMA quick_check").all()
            let result = rows.first.flatMap { try? $0.decode(column: "quick_check", as: String.self) } ?? "unknown"
            line(result == "ok", "Index", result == "ok" ? app.attic.databasePath : "SQLite says: \(result). Restore a backup with: attic restore <file>")
        }

        let settings = try await app.settings.current()
        line(settings.setupComplete ? true : nil, "Setup", settings.setupComplete ? "complete" : "not finished — open /setup from your home network")
        line(settings.lanURL != nil ? true : nil, "Home address", settings.lanURL ?? "not set")
        line(true, "Remote address", settings.remoteURL ?? "home only")
        let owners = try await UserRecord.query(on: app.db).filter(\.$role == .owner).count()
        line(owners == 1 ? true : false, "Owner", owners == 1 ? "1 owner" : "\(owners) owners — run setup again with: attic setup reset")

        let last = try await app.marker(Markers.lastBackup).flatMap(AtticJSON.parse)
        let stale = last.map { Date().timeIntervalSince($0) > 2 * 86400 } ?? true
        line(stale ? nil : true, "Index backup", last.map { "last \($0.formatted())" } ?? "none yet — run: attic backup")

        console.print(problems == 0 ? "Everything Attic needs is in place." : "\(problems) problem\(problems == 1 ? "" : "s") found.")
        if problems > 0 { throw ExitCode(1) }
    }
}

/// Ends a command with an exit status, without a crash report.
public struct ExitCode: Error, CustomStringConvertible {
    public var code: Int32
    public init(_ code: Int32) { self.code = code }
    public var description: String { "exit \(self.code)" }
}

/// Copies the index with `VACUUM INTO`, safe while Attic runs.
struct BackupCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Option(name: "to", help: "Folder for the backup (default: the backups folder)")
        var to: String?
    }

    var help: String { "Backs up the index (accounts, links, versions and history)." }

    func run(using context: CommandContext, signature: Signature) async throws {
        let path = try await Backup.run(context.application, to: signature.to)
        context.console.print("Backed up the index to \(path)")
        context.console.print("Your files themselves are under \(context.application.attic.dataDisplayPath); back that folder up with the NAS's own tools.")
    }
}

/// Puts a backup of the index back. Run with Attic stopped:
/// `docker compose run --rm attic restore /system/backups/attic-….sqlite`.
public struct RestoreCommand: AsyncCommand {
    public struct Signature: CommandSignature {
        @Argument(name: "file", help: "The backup to restore")
        var file: String

        public init() {}
    }

    public var help: String { "Replaces the index with a backup. Stop Attic first." }

    public func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let source = signature.file
        guard FileManager.default.fileExists(atPath: source) else {
            context.console.error("There's no file at \(source).")
            throw ExitCode(1)
        }
        guard Self.looksLikeSQLite(source) else {
            context.console.error("\(source) isn't an Attic index backup.")
            throw ExitCode(1)
        }
        let target = app.attic.databasePath
        // `--yes` (or `-y`) answers this for scripts.
        guard context.console.confirm("Replace the index at \(target) with \(source)? The current one is kept as a backup.") else { return }
        // Keep what's there now, in case the backup is the wrong one. A damaged index can't
        // be backed up, but its files are kept as they are.
        let backup = try? await Backup.run(app, to: app.attic.backupsPath + "/before-restore")
        try await app.asyncShutdownDatabases()
        let aside = try Self.replaceIndex(with: source, config: app.attic)
        // The backup holds the same thing in one file.
        if backup != nil { try? FileManager.default.removeItem(atPath: (aside as NSString).deletingLastPathComponent) }
        let kept = backup ?? aside
        context.console.print("Restored \(source).")
        context.console.print("The previous index is at \(kept).")
        context.console.print("Start Attic again; it rescans /data and reconnects files to the restored index.")
    }

    /// Moves the index's files to a folder of their own and puts `source` in their place.
    /// Returns where the old index went.
    static func replaceIndex(with source: String, config: AtticConfig) throws -> String {
        let manager = FileManager.default
        let target = config.databasePath
        let stamp = Int(Date().timeIntervalSince1970)
        // Copied first, so a full disk leaves the old index where it was.
        let incoming = target + ".restoring"
        try? manager.removeItem(atPath: incoming)
        try manager.copyItem(atPath: source, toPath: incoming)
        let folder = config.backupsPath + "/before-restore/files-\(stamp)-\(UUID().uuidString.prefix(4))"
        try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let name = (target as NSString).lastPathComponent
        for suffix in ["", "-wal", "-shm"] where manager.fileExists(atPath: target + suffix) {
            try manager.moveItem(atPath: target + suffix, toPath: folder + "/" + name + suffix)
        }
        try manager.moveItem(atPath: incoming, toPath: target)
        return folder + "/" + name
    }

    /// `attic restore <file>` when the index is too damaged for Attic to start at all, which
    /// is when a restore is needed most. Returns false if the arguments name no usable backup.
    public static func restoreWithoutIndex(arguments: [String], config: AtticConfig, reason: any Error) throws -> Bool {
        let console = Terminal()
        guard let command = arguments.firstIndex(of: "restore"),
              let source = arguments[(command + 1)...].first(where: { !$0.hasPrefix("-") }),
              FileManager.default.fileExists(atPath: source), Self.looksLikeSQLite(source)
        else { return false }
        console.warning("The index at \(config.databasePath) can't be opened: \(reason)")
        if arguments.contains("--yes") || arguments.contains("-y") { console.confirmOverride = true }
        guard console.confirm("Replace it with \(source)? The damaged one is kept.") else { return true }
        let kept = try Self.replaceIndex(with: source, config: config)
        console.print("Restored \(source).")
        console.print("The damaged index is at \(kept).")
        console.print("Start Attic again; it rescans /data and reconnects files to the restored index.")
        return true
    }

    static func looksLikeSQLite(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        return header.starts(with: Data("SQLite format 3".utf8))
    }
}

/// `attic move restore --file <file>`: the setup page's Restore from another NAS, for when the
/// page can't be used (the old index was copied over too, say). Run with Attic stopped;
/// the restore goes in when it starts. `attic move check` checks every file's ID.
struct MoveCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Argument(name: "action", help: "restore or check")
        var action: String
        @Option(name: "file", help: "The .atticmove file, for restore")
        var file: String?
        @Flag(name: "accept-missing", help: "Restore even if some files aren't in the data folder")
        var acceptMissing: Bool
    }

    var help: String { "Restores a move file from another NAS (Attic stopped), or checks every file's ID." }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let console = context.console
        switch signature.action {
        case "check":
            let report = try await MoveRestore.checkFiles(app, repair: false)
            console.print("\(report.found) of \(report.checked) files and folders found; \(report.stamped) need their ID written back, \(report.missing) missing, \(report.conflicts) conflicts.")
            for path in report.missingExamples { console.print("  missing: \(path)") }
            if !report.isClean { throw ExitCode(1) }
        case "restore":
            guard let file = signature.file, FileManager.default.fileExists(atPath: file) else {
                console.error("Name the .atticmove file: attic move restore --file /data/attic-….atticmove")
                throw ExitCode(1)
            }
            let passphrase = console.ask("Passphrase:", isSecure: true)
            do {
                let outcome = try await MoveRestore.stage(
                    MoveRestore.Request(bundlePath: file, passphrase: passphrase, acceptMissing: signature.acceptMissing),
                    config: app.attic, knownMigrations: MoveRestore.knownMigrations(app), logger: app.logger,
                )
                console.print("\(outcome.report.found) of \(outcome.report.checked) files and folders found.")
                console.print("Ready: start Attic and it becomes \(outcome.manifest.serverName) from the old NAS.")
            } catch let failure as MoveRestore.Failure {
                console.error(failure.description)
                if case let .filesMissing(_, report) = failure {
                    for path in report.missingExamples { console.print("  missing: \(path)") }
                    console.print("Copy them and try again, or add --accept-missing.")
                }
                throw ExitCode(1)
            }
        default:
            console.error("Use: attic move restore --file <file>, or attic move check")
            throw ExitCode(1)
        }
    }
}

/// `attic setup reset`: back to setup mode, keeping accounts and files.
struct SetupCommand: AsyncCommand {
    struct Signature: CommandSignature {
        @Argument(name: "action", help: "reset")
        var action: String
    }

    var help: String { "attic setup reset — run the setup wizard again. Accounts and files are kept." }

    func run(using context: CommandContext, signature: Signature) async throws {
        guard signature.action == "reset" else {
            context.console.error("Use: attic setup reset")
            throw ExitCode(1)
        }
        _ = try await context.application.settings.update {
            $0.setupComplete = false
            $0.setupStepsDone = []
        }
        context.console.print("Attic is back in setup mode. Restart it and look for the new setup token in the log:")
        context.console.print("  docker restart attic && docker logs attic")
    }
}

extension Application {
    /// Closes the database connections so the file can be replaced.
    func asyncShutdownDatabases() async throws {
        await self.databases.shutdownAsync()
    }
}
