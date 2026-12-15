import AtticAPI
import Vapor

/// What's left of the Server pages on the server side: the move file's download, and the
/// old `/admin` addresses. The pages themselves are the React app's (`web/src/areas/admin`),
/// with their data from `AdminWebAPIController`. Reachable from the home network (and
/// Tailscale) only, unless the owner allows it from anywhere.
struct AdminWebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get("server", "move", "file", use: self.downloadMoveFile)
        // The Server pages lived under /admin: old bookmarks and links land on the new address.
        routes.get("admin", use: self.oldAddress)
        routes.get("admin", "**", use: self.oldAddress)
    }

    @Sendable
    func oldAddress(req: Request) async throws -> Response {
        let path = "/server" + req.url.path.dropFirst("/admin".count)
        return req.redirect(to: path + (req.url.query.map { "?" + $0 } ?? ""), redirectType: .permanent)
    }

    func requireAdmin(_ req: Request) async throws {
        let context = try Web.requireUser(req)
        guard context.user.role.isAdmin else { throw Abort(.forbidden) }
        let settings = try await req.settings.current()
        guard Web.isLocal(req) || settings.remoteAdminAllowed else {
            throw Abort(.notFound)
        }
    }

    @Sendable
    func downloadMoveFile(req: Request) async throws -> Response {
        try await self.requireAdmin(req)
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

    /// The last file check, on Server › Move and after a restore in setup.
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
}
