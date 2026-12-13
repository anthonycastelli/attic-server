import AtticAPI
import Fluent
import Vapor

/// An invite or sign-in code opened in a browser: `/join/<code>`. The person checks their
/// name and email, picks a password, and lands in their Attic signed in. No app needed;
/// the page offers the app for anyone who has it.
struct JoinWebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get("join", ":code", use: self.page)
        routes.post("join", ":code", use: self.join)
    }

    struct Context: Encodable {
        var title: String
        var serverName: String
        var code: String
        /// A first invite, or a new code for someone who already had an account.
        var isReset: Bool
        var username: String
        var initials: String
        var displayName: String
        var email: String
        var expires: String
        var appURL: String
        var error: String?
        var errorField: String?
    }

    struct Form: Content {
        var displayName: String?
        var email: String?
        var password: String
        var confirm: String
    }

    func code(_ req: Request) throws -> String {
        guard let code = req.parameters.get("code"), !code.isEmpty, code.count <= 64 else { throw Abort(.notFound) }
        return code
    }

    func context(_ req: Request, user: UserRecord, code: String, form: Form? = nil,
                 error: String? = nil, errorField: String? = nil) async throws -> Context {
        let settings = try await req.settings.current()
        let server = settings.publicBaseURL ?? URL(string: "http://\(req.headers.first(name: .host) ?? "attic.local")")!
        return Context(
            title: "Join \(settings.name)",
            serverName: settings.name,
            code: code,
            isReset: user.passwordHash != nil,
            username: user.username,
            initials: Web.initials(form?.displayName ?? user.displayName),
            displayName: form?.displayName ?? user.displayName,
            email: form?.email ?? user.email ?? "",
            expires: user.inviteExpiresAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "",
            appURL: InviteLink(server: server, code: code).url.absoluteString,
            error: error,
            errorField: errorField,
        )
    }

    /// An expired or used code: say so plainly, rather than a bare 404.
    func invalid(_ req: Request) async throws -> Response {
        await req.application.signInLimiter.recordFailure("ip:" + req.clientIP)
        let settings = try await req.settings.current()
        let view: View = try await req.view.render("message", Message(
            title: "Invite expired – \(settings.name)",
            serverName: settings.name,
            heading: "This invite has expired",
            message: "Invite links work once, for 14 days. Ask the person who runs this Attic to send you a new one.",
            actionHref: "/login",
            actionTitle: "Go to Sign In",
        ))
        let response = Web.html(view, status: .notFound)
        return WebController.uncached(response)
    }

    struct Message: Encodable {
        var title: String
        var serverName: String
        var heading: String
        var message: String
        var actionHref: String?
        var actionTitle: String?
    }

    @Sendable
    func page(req: Request) async throws -> Response {
        let code = try self.code(req)
        try await req.application.signInLimiter.check("ip:" + req.clientIP)
        guard let user = try await req.accounts.invitedUser(code: code), user.status != .disabled else {
            return try await self.invalid(req)
        }
        let view: View = try await req.view.render("join", self.context(req, user: user, code: code))
        let response = Web.html(view, status: .ok)
        return WebController.uncached(response)
    }

    @Sendable
    func join(req: Request) async throws -> Response {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        let code = try self.code(req)
        let form = try req.content.decode(Form.self)
        guard let user = try await req.accounts.invitedUser(code: code), user.status != .disabled else {
            return try await self.invalid(req)
        }
        func fail(_ message: String, field: String?) async throws -> Response {
            let view: View = try await req.view.render("join", self.context(req, user: user, code: code, form: form,
                                                                      error: message, errorField: field))
            let response = Web.html(view, status: .badRequest)
            return WebController.uncached(response)
        }
        let name = (form.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (form.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return try await fail("Enter your name.", field: "displayName") }
        if !email.isEmpty, !AdminPeopleController.looksLikeEmail(email) {
            return try await fail("That email address doesn't look right.", field: "email")
        }
        guard form.password.count >= 10 else { return try await fail("Use at least 10 characters for your password.", field: "password") }
        guard form.password == form.confirm else { return try await fail("The two passwords don't match.", field: "confirm") }

        user.displayName = String(name.prefix(80))
        user.email = email.isEmpty ? nil : email
        try await user.update(on: req.db)
        do {
            let tokens = try await req.accounts.redeemInvite(
                RedeemInviteRequest(code: code, password: form.password, deviceName: WebController.deviceName(req), platform: .web),
                ip: req.clientIP,
            )
            let response = req.redirect(to: "/browse?welcome=1")
            WebController.setSession(tokens, remember: true, on: response, req: req)
            return response
        } catch let error as AtticError {
            return try await fail(error.reason, field: nil)
        }
    }
}
