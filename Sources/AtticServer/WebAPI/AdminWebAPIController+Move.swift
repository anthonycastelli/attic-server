import AtticAPI
import Vapor

/// Server › Move: moving Attic to another NAS. Makes the sealed move file and keeps Attic
/// read-only until the new NAS takes over (or the move is cancelled), and shows the last
/// file check, which runs on its own after a restore. The file itself downloads from
/// `GET /server/move/file` (`AdminWebController`).
extension AdminWebAPIController {
    struct MovePage: Encodable {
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
        var check: AdminWebController.CheckView?
    }

    static func movePage(_ req: Request) async throws -> MovePage {
        let settings = try await req.settings.current()
        let config = req.attic
        let state = req.application.moveMode.state
        let bundle = state.map(\.bundlePath).flatMap { $0.isEmpty ? nil : $0 }
        let size = bundle.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? NSNumber }
        var check: AdminWebController.CheckView?
        if let raw = try await req.application.marker(Markers.lastFileCheck),
           let last = try? MoveBundle.decoder.decode(MoveRestore.LastCheck.self, from: Data(raw.utf8))
        {
            check = AdminWebController.CheckView(at: last.at, report: last.report)
        }
        return MovePage(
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
        )
    }

    @Sendable
    func move(req: Request) async throws -> Response {
        _ = try await Self.requireAdmin(req)
        return try await Self.json(Self.movePage(req))
    }

    struct MoveBody: Content {
        var passphrase: String?
        var confirm: String?
    }

    @Sendable
    func prepareMove(req: Request) async throws -> Response {
        let (context, _) = try await Self.requireAdmin(req)
        let body = try req.content.decode(MoveBody.self)
        let passphrase = body.passphrase ?? ""
        guard passphrase.count >= MoveBundle.minimumPassphraseLength else {
            throw AtticError(.badRequest, "Choose a passphrase of at least \(MoveBundle.minimumPassphraseLength) characters.")
        }
        guard passphrase == body.confirm else { throw AtticError(.badRequest, "The two passphrases don't match.") }
        do {
            try await MoveExport.prepare(req.application, passphrase: passphrase, cheapKey: req.attic.isTesting)
        } catch let error as MoveError {
            throw AtticError(.badRequest, error.description)
        }
        await req.accounts.audit(user: context.user, action: "move_prepared", detail: "", ip: req.clientIP)
        return try await Self.json(Self.movePage(req))
    }

    @Sendable
    func cancelMove(req: Request) async throws -> Response {
        let (context, _) = try await Self.requireAdmin(req)
        try await MoveExport.cancel(req.application)
        await req.accounts.audit(user: context.user, action: "move_cancelled", detail: "", ip: req.clientIP)
        return try await Self.json(Self.movePage(req))
    }

    /// Checks every indexed file and writes back any missing IDs, as after a restore.
    @Sendable
    func checkMoveFiles(req: Request) async throws -> Response {
        _ = try await Self.requireAdmin(req)
        // Mid-move this NAS's index is frozen: only look.
        try await MoveRestore.checkFiles(req.application, repair: !req.application.moveMode.isMoving)
        return try await Self.json(Self.movePage(req))
    }
}
