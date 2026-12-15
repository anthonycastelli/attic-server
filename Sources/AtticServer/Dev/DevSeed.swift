import AtticAPI
import Fluent
import Foundation
import Vapor

/// `attic --dev`: an in-memory server with a family, files, a shared folder and links, so
/// the apps and web pages have something to show. Never runs outside development.
enum DevSeed {
    /// Development-only sign-ins, listed on /_dev. Not used anywhere else.
    static let password = "attic-dev-password"
    static let people: [(username: String, name: String, role: UserRole)] = [
        ("alex", "Alex Smith", .owner),
        ("jordan", "Jordan Smith", .admin),
        ("riley", "Riley Smith", .member),
        ("june", "June Smith", .member),
    ]

    static func run(_ app: Application) async throws {
        guard app.attic.isDevelopment else { return }
        if try await UserRecord.query(on: app.db).count() > 0 { return }
        let base = "http://127.0.0.1:\(app.attic.httpPort)"
        _ = try await app.settings.update {
            $0.name = "Smith Family Attic"
            $0.lanURL = base
            $0.setupComplete = true
            $0.setupStepsDone = SetupController.steps.map(\.id)
        }

        var users: [String: UserRecord] = [:]
        for person in self.people {
            let user: UserRecord
            if person.role == .owner {
                user = try await app.accounts.createOwner(username: person.username, displayName: person.name, email: nil, password: self.password)
            } else {
                (user, _) = try await app.accounts.createUser(AdminCreateUserRequest(
                    username: person.username, displayName: person.name, role: person.role, quotaBytes: 50_000_000_000,
                ))
                user.passwordHash = try await app.accounts.hashPassword(self.password)
                user.status = .active
                user.inviteCodeHash = nil
                try await user.update(on: app.db)
            }
            users[person.username] = user
        }

        guard let alex = users["alex"],
              let root = try await app.store.personalSpace(of: alex.requireID()).rootItemID
        else { return }
        let actor = try Actor(userID: alex.requireID(), deviceName: "Dev seed")

        let documents = try await app.store.createFolder(name: "Documents", in: root, by: actor)
        let taxes = try await app.store.createFolder(name: "Taxes", in: documents.requireID(), by: actor)
        _ = try await app.store.writeFile(Data("2025 return — filed April 3.\n".utf8), named: "Taxes 2025.txt", in: taxes.requireID(), by: actor)
        _ = try await app.store.writeFile(Data("# Kitchen remodel\n\n- Cabinets: oak\n- Counter: quartz\n".utf8), named: "Kitchen remodel.md", in: documents.requireID(), by: actor)
        _ = try await app.store.writeFile(Data("milk, eggs, coffee\n".utf8), named: "Groceries.txt", in: root, by: actor)

        let lake = try await app.store.createFolder(name: "Lake House 2026", in: root, by: actor)
        _ = try await app.store.writeFile(Self.tinyPNG, named: "Lake sunset.png", in: lake.requireID(), by: actor)
        _ = try await app.store.writeFile(Data("Arrive Friday, canoe race Saturday.\n".utf8), named: "Plans.txt", in: lake.requireID(), by: actor)

        let photos = try await app.store.createFolder(name: "Family Photos", in: root, by: actor)
        _ = try await app.store.writeFile(Self.tinyPNG, named: "Grandma June.png", in: photos.requireID(), by: actor)
        for person in ["jordan", "riley", "june"] {
            _ = try await app.store.share(photos.requireID(), with: person, role: person == "june" ? .viewer : .editor, by: actor)
        }

        let context = try AuthContext(user: alex, userID: alex.requireID(), deviceID: UUID(), deviceName: "Dev seed", platform: .web, scopes: [.full])
        _ = try await app.sharing.create(CreateShareLinkRequest(kind: .public, expiresInDays: 30), for: lake.requireID(), by: context)
        _ = try await app.sharing.create(CreateShareLinkRequest(kind: .private, password: "boathouse", expiresInDays: 7), for: taxes.requireID(), by: context)
        app.logger.notice("Dev seed ready: sign in at \(base)/login as alex / \(self.password). Accounts and links: \(base)/_dev")
    }

    /// A 1×1 amber PNG.
    static let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4+vb7fwAJYQPkTijJNgAAAABJRU5ErkJggg==")!
}

/// Seeds the dev server once it has booted.
struct DevSeedLifecycle: LifecycleHandler {
    func didBootAsync(_ app: Application) async throws {
        // ATTIC_DEV_SETUP=1 skips the seed, so the dev server starts in the setup wizard.
        if Environment.get("ATTIC_DEV_SETUP") == "1" { return }
        try await DevSeed.run(app)
    }
}

/// `/_dev`: the seeded accounts and links, in development only.
struct DevController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get("_dev", use: self.index)
    }

    @Sendable
    func index(req: Request) async throws -> Response {
        guard req.attic.isDevelopment else { throw Abort(.notFound) }
        let links = try await ShareLinkRecord.query(on: req.db).filter(\.$revokedAt == nil).all()
        var html = """
        <!doctype html><meta charset="utf-8"><title>Attic dev</title><style>body{font:15px/1.5 system-ui,sans-serif}</style>
        <main style="max-width:720px;margin:40px auto;padding:0 20px">
        <h1>Attic dev server</h1><p class="lede">In-memory data, reset on every start. Password for everyone: <code>\(DevSeed.password)</code></p>
        <h2>People</h2><ul>
        """
        for person in DevSeed.people {
            html += "<li><strong>\(person.username)</strong> — \(person.name), \(person.role.rawValue)</li>"
        }
        html += "</ul><h2>Links</h2><ul>"
        for link in links {
            let item = try await ItemRecord.find(link.itemID, on: req.db)
            html += "<li><a href=\"/files/\(link.token)\">\(item?.name ?? "?")</a>\(link.passwordHash == nil ? "" : " — password <code>boathouse</code>")</li>"
        }
        html += """
        </ul><h2>Pages</h2><ul>
        <li><a href="/login">Sign in</a> · <a href="/browse">Files</a> · <a href="/server">Server</a></li>
        <li><a href="/.well-known/oauth-authorization-server">OAuth metadata</a> · MCP at <code>/mcp</code></li>
        </ul></main>
        """
        let response = Response(status: .ok, body: .init(string: html))
        response.headers.contentType = .html
        return response
    }
}
