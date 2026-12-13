import AtticAPI
import Vapor

/// Server › Move: moving Attic to another NAS. Makes the sealed move file and keeps Attic
/// read-only until the new NAS takes over (or the move is cancelled), and shows the last
/// file check, which runs on its own after a restore.
extension AdminWebController {
    struct MoveContext: Encodable {
        var title = "Move to another NAS – Attic server"
        var section = "admin"
        var tab = "move"
        var user: Web.ShellUser
        var isMoving: Bool
        var startedAt: String?
        var bundleName: String?
        var bundleDisplay: String?
        var bundleSize: String?
        var dataFolder: String
        var moveFolder: String
        var serverName: String
        var homeAddress: String
        var localName: String?
        var hasRemote: Bool
        var remoteAddress: String?
        var usesTailscale: Bool
        var minimumLength = MoveBundle.minimumPassphraseLength
        var check: CheckView?
        var notice: String?
        var error: String?
    }

    struct CheckView: Encodable {
        var at: String
        var checked: Int
        var found: Int
        var stamped: Int
        var retimed: Int
        var missing: Int
        var conflicts: Int
        var unwritable: Int
        var versionsChecked: Int
        var versionsMissing: Int
        var missingExamples: [String]
        var missingSpaces: [String]
        var ok: Bool

        init(at: Date, report: FileIdentityCheck.Report) {
            self.at = at.formatted(date: .abbreviated, time: .shortened)
            self.checked = report.checked
            self.found = report.found
            self.stamped = report.stamped
            self.retimed = report.retimed
            self.missing = report.missing
            self.conflicts = report.conflicts
            self.unwritable = report.unwritable
            self.versionsChecked = report.versionsChecked
            self.versionsMissing = report.versionsMissing
            self.missingExamples = report.missingExamples
            self.missingSpaces = report.missingSpaces
            self.ok = report.isClean
        }
    }

    func moveContext(_ req: Request, notice: String? = nil, error: String? = nil) async throws -> MoveContext {
        let (_, me, settings) = try await self.requireAdmin(req)
        let config = req.attic
        let state = req.application.moveMode.state
        let bundle = state.map(\.bundlePath).flatMap { $0.isEmpty ? nil : $0 }
        let size = bundle.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? NSNumber }
        var check: CheckView?
        if let raw = try await req.application.marker(Markers.lastFileCheck),
           let last = try? MoveBundle.decoder.decode(MoveRestore.LastCheck.self, from: Data(raw.utf8))
        {
            check = CheckView(at: last.at, report: last.report)
        }
        return MoveContext(
            user: Web.shellUser(me),
            isMoving: state != nil,
            startedAt: state.map { $0.startedAt.formatted(date: .abbreviated, time: .shortened) },
            bundleName: bundle.map { ($0 as NSString).lastPathComponent },
            bundleDisplay: bundle.map(config.displayPath),
            bundleSize: size.map { ByteCountFormatter.string(fromByteCount: $0.int64Value, countStyle: .file) },
            dataFolder: config.dataDisplayPath,
            moveFolder: config.displayPath(MoveExport.folder(config)),
            serverName: settings.name,
            homeAddress: settings.lanURL ?? "not set",
            localName: settings.homeNetworkMode == .atticLocal ? settings.lanBaseURL?.host().flatMap { $0.hasSuffix(".local") ? $0 : nil } : nil,
            hasRemote: settings.remoteURL != nil,
            remoteAddress: settings.remoteURL,
            usesTailscale: settings.tailscale != nil,
            check: check,
            notice: notice,
            error: error,
        )
    }

    @Sendable
    func movePage(req: Request) async throws -> View {
        let notice: String? = if req.query[String.self, at: "ready"] != nil {
            "The move file is ready, and Attic is read-only until the move is done."
        } else if req.query[String.self, at: "cancelled"] != nil {
            "The move is cancelled. Attic takes changes again, and the move file is deleted."
        } else if req.query[String.self, at: "checked"] != nil {
            "The file check is done."
        } else {
            nil
        }
        return try await req.view.render("admin-move", self.moveContext(req, notice: notice))
    }

    struct MoveForm: Content {
        var passphrase: String?
        var confirm: String?
    }

    @Sendable
    func prepareMove(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, _) = try await self.requireAdmin(req)
        let form = try req.content.decode(MoveForm.self)
        let passphrase = form.passphrase ?? ""
        func again(_ error: String) async throws -> Response {
            try await req.view.render("admin-move", self.moveContext(req, error: error)).encodeResponse(status: .badRequest, for: req)
        }
        guard passphrase.count >= MoveBundle.minimumPassphraseLength else {
            return try await again("Choose a passphrase of at least \(MoveBundle.minimumPassphraseLength) characters.")
        }
        guard passphrase == form.confirm else { return try await again("The two passphrases don't match.") }
        do {
            try await MoveExport.prepare(req.application, passphrase: passphrase, cheapKey: req.attic.isTesting)
        } catch let error as MoveError {
            return try await again(error.description)
        }
        await req.accounts.audit(user: context.user, action: "move_prepared", detail: "", ip: req.clientIP)
        return req.redirect(to: "/server/move?ready=1")
    }

    @Sendable
    func downloadMoveFile(req: Request) async throws -> Response {
        _ = try await self.requireAdmin(req)
        guard let path = req.application.moveMode.state?.bundlePath, !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            throw Abort(.notFound)
        }
        let response = try await req.fileio.asyncStreamFile(at: path)
        let name = (path as NSString).lastPathComponent
        response.headers.replaceOrAdd(name: .contentType, value: "application/octet-stream")
        response.headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"\(name)\"")
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    @Sendable
    func cancelMove(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let (context, _, _) = try await self.requireAdmin(req)
        try await MoveExport.cancel(req.application)
        await req.accounts.audit(user: context.user, action: "move_cancelled", detail: "", ip: req.clientIP)
        return req.redirect(to: "/server/move?cancelled=1")
    }

    /// Checks every indexed file and writes back any missing IDs, as after a restore.
    @Sendable
    func checkMoveFiles(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        _ = try await self.requireAdmin(req)
        // Mid-move this NAS's index is frozen: only look.
        try await MoveRestore.checkFiles(req.application, repair: !req.application.moveMode.isMoving)
        return req.redirect(to: "/server/move?checked=1")
    }
}
