import AtticAPI
import Fluent
import Vapor

/// Joining from an invite or a new sign-in code in a browser (`/join/<code>` in the web app):
/// what the page shows, and redeeming the code with a name, an email and a password, which
/// signs the browser in. No session needed; the code is the proof.
struct JoinAPI {
    func boot(_ web: any RoutesBuilder) {
        web.get("join", ":code", use: self.invite)
        web.post("join", ":code", use: self.join)
    }

    struct Invite: Encodable {
        /// A new sign-in code for someone who already had an account: they choose a new password.
        var isReset: Bool
        var username: String
        var displayName: String
        var email: String
        var expires: String
        /// The same invite for the Attic apps.
        var appURL: String
    }

    func code(_ req: Request) throws -> String {
        guard let code = req.parameters.get("code"), !code.isEmpty, code.count <= 64 else { throw Self.expired }
        return code
    }

    /// An expired or used code: said plainly, and counted against guessing.
    static let expired = WebAPI.Problem(
        .notFound,
        "Invite links work once, for 14 days. Ask the person who runs this Attic to send you a new one.",
        code: "inviteExpired",
    )

    /// Stops guessing codes, on the page and in the form alike.
    func checkLimit(_ req: Request) async throws {
        guard await req.application.signInLimiter.isLocked("ip:" + req.clientIP) else { return }
        throw WebAPI.Problem(.tooManyRequests, "Too many tries. Wait a few minutes and try again.", code: "tooManyTries")
    }

    func invitedUser(_ req: Request, code: String) async throws -> UserRecord {
        guard let user = try await req.accounts.invitedUser(code: code), user.status != .disabled else {
            await req.application.signInLimiter.recordFailure("ip:" + req.clientIP)
            throw Self.expired
        }
        return user
    }

    @Sendable
    func invite(req: Request) async throws -> Response {
        try await WebAPI.answering(req) {
            let code = try self.code(req)
            try await self.checkLimit(req)
            let user = try await self.invitedUser(req, code: code)
            let settings = try await req.settings.current()
            let server = settings.publicBaseURL ?? URL(string: "http://\(req.headers.first(name: .host) ?? "attic.local")")!
            return try WebAPI.json(Invite(
                isReset: user.passwordHash != nil,
                username: user.username,
                displayName: user.displayName,
                email: user.email ?? "",
                expires: user.inviteExpiresAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "",
                appURL: InviteLink(server: server, code: code).url.absoluteString,
            ))
        }
    }

    struct JoinBody: Content {
        var displayName: String?
        var email: String?
        var password: String
        var confirm: String
    }

    struct Joined: Encodable {
        var next: String
    }

    @Sendable
    func join(req: Request) async throws -> Response {
        try await WebAPI.answering(req) {
            try WebAPI.requireWebHeader(req)
            let code = try self.code(req)
            let body = try req.content.decode(JoinBody.self)
            try await self.checkLimit(req)
            let user = try await self.invitedUser(req, code: code)
            func fail(_ message: String, field: String?) -> WebAPI.Problem {
                WebAPI.Problem(.badRequest, message, code: field ?? "invalid", field: field)
            }
            let name = (body.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let email = (body.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { throw fail("Enter your name.", field: "displayName") }
            if !email.isEmpty, !AdminPeopleController.looksLikeEmail(email) {
                throw fail("That email address doesn't look right.", field: "email")
            }
            guard body.password.count >= 10 else { throw fail("Use at least 10 characters for your password.", field: "password") }
            guard body.password == body.confirm else { throw fail("The two passwords don't match.", field: "confirm") }

            user.displayName = String(name.prefix(80))
            user.email = email.isEmpty ? nil : email
            try await user.update(on: req.db)
            let tokens: TokenResponse
            do {
                tokens = try await req.accounts.redeemInvite(
                    RedeemInviteRequest(code: code, password: body.password, deviceName: WebController.deviceName(req), platform: .web),
                    ip: req.clientIP,
                )
            } catch let error as AtticError {
                throw fail(error.reason, field: nil)
            }
            let response = try WebAPI.json(Joined(next: "/browse"))
            WebController.setSession(tokens, remember: true, on: response, req: req)
            return response
        }
    }
}
