import AtticAPI
import Fluent
import Vapor

/// The signed-in web pages: sign-in, the file browser, links and trash.
struct WebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get(use: self.home)
        routes.get("login", use: self.loginPage)
        routes.post("login", use: self.login)
        routes.post("logout", use: self.logout)
        routes.get("browse", use: self.browseRoot)
        routes.get("browse", ":itemID", use: self.browse)
        routes.get("item", ":itemID", use: self.browse)
        routes.get("download", ":itemID", use: self.download)
        routes.get("view", ":itemID", use: self.view)
        routes.get("search", use: self.search)
        routes.get("links", use: self.links)
        routes.get("trash", use: self.trash)
    }

    @Sendable
    func home(req: Request) async throws -> Response {
        if !(try await req.settings.current().setupComplete), try await UserRecord.query(on: req.db).count() == 0 {
            return req.redirect(to: "/setup")
        }
        return req.redirect(to: req.authContext == nil ? "/login" : "/browse")
    }

    // MARK: Sign-in

    struct LoginContext: Encodable {
        var title = "Sign In – Attic"
        var serverName: String
        var next: String
        var username: String
        var error: String?
        var needsCode: Bool
        /// Google and Apple buttons, when the owner set them up.
        var appleOnWeb = false
        var google = false
        /// `next`, ready to go in a query string.
        var nextQuery = "%2Fbrowse"
        /// A Google or Apple sign-in waiting for its two-factor code.
        var pending: String?

        init(serverName: String, next: String, username: String, error: String? = nil, needsCode: Bool,
             settings: ServerSettings? = nil, pending: String? = nil)
        {
            self.serverName = serverName
            self.next = next
            self.username = username
            self.error = error
            self.needsCode = needsCode
            self.nextQuery = next.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "%2Fbrowse"
            self.pending = pending
            if let availability = settings?.signInAvailability {
                self.appleOnWeb = availability.appleOnWeb
                self.google = availability.google
            }
        }
    }

    /// The web session is the device's refresh token, kept in an HttpOnly cookie.
    static func setSession(_ tokens: TokenResponse, on response: Response, req: Request) {
        self.setSession(token: tokens.refreshToken, on: response, req: req)
    }

    /// How long a web session lasts without being used. Each visit starts it over, so
    /// someone who uses Attic stays signed in until they sign out or the device is removed.
    static let sessionLifetime: TimeInterval = 180 * 86400

    static func setSession(token: String, on response: Response, req: Request) {
        response.cookies[AuthenticateMiddleware.sessionCookie] = HTTPCookies.Value(
            string: token,
            expires: Date().addingTimeInterval(self.sessionLifetime),
            maxAge: Int(self.sessionLifetime),
            path: "/",
            isSecure: Web.isHTTPS(req),
            isHTTPOnly: true,
            sameSite: .lax,
        )
    }

    struct LoginForm: Content {
        var username: String
        var password: String
        var code: String?
        var next: String?
    }

    /// Only same-site paths, so the sign-in page can't be used to bounce people elsewhere.
    static func safeNext(_ next: String?) -> String {
        guard let next, next.hasPrefix("/"), !next.hasPrefix("//"), !next.hasPrefix("/\\") else { return "/browse" }
        return next
    }

    @Sendable
    func loginPage(req: Request) async throws -> View {
        let settings = try await req.settings.current()
        return try await req.view.render("login", LoginContext(
            serverName: settings.name,
            next: Self.safeNext(req.query[String.self, at: "next"]),
            username: "",
            needsCode: false,
            settings: settings,
        ))
    }

    @Sendable
    func login(req: Request) async throws -> Response {
        let form = try req.content.decode(LoginForm.self)
        let settings = try await req.settings.current()
        var context = LoginContext(serverName: settings.name, next: Self.safeNext(form.next), username: form.username,
                                   needsCode: false, settings: settings)
        do {
            let agent = req.headers.first(name: .userAgent).map(Self.browserName) ?? "Web browser"
            let tokens = try await req.accounts.login(
                LoginRequest(username: form.username, password: form.password, deviceName: agent, platform: .web,
                             totpCode: form.code?.isEmpty == false ? form.code : nil),
                ip: req.clientIP,
            )
            let response = req.redirect(to: context.next)
            Self.setSession(tokens, on: response, req: req)
            return response
        } catch let error as AtticError {
            context.error = error.code == .twoFactorRequired ? nil : error.reason
            context.needsCode = error.code == .twoFactorRequired || form.code != nil
            return try await req.view.render("login", context).encodeResponse(status: .unauthorized, for: req)
        }
    }

    static func browserName(_ agent: String) -> String {
        let browser = agent.contains("Firefox") ? "Firefox" : agent.contains("Edg/") ? "Edge"
            : agent.contains("Chrome") ? "Chrome" : agent.contains("Safari") ? "Safari" : "Web browser"
        let system = agent.contains("iPhone") ? "iPhone" : agent.contains("iPad") ? "iPad" : agent.contains("Mac OS") ? "Mac"
            : agent.contains("Windows") ? "Windows" : agent.contains("Android") ? "Android" : agent.contains("Linux") ? "Linux" : nil
        return system.map { "\(browser) on \($0)" } ?? browser
    }

    @Sendable
    func logout(req: Request) async throws -> Response {
        // A form post from another site mustn't sign people out.
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
        if let context = req.authContext, context.platform == .web,
           let device = try await DeviceRecord.find(context.deviceID, on: req.db)
        {
            device.revokedAt = Date()
            try await device.update(on: req.db)
        }
        let response = req.redirect(to: "/login")
        response.cookies[AuthenticateMiddleware.sessionCookie] = HTTPCookies.Value(string: "", expires: Date(timeIntervalSince1970: 0), maxAge: 0, path: "/")
        return response
    }

    // MARK: Browsing

    struct Row: Encodable {
        var id: UUID
        var name: String
        var href: String
        var icon: String
        var thumb: String?
        var meta: String
        var modified: String
        var size: String
        var isFile: Bool
        var isShared: Bool
        var hasLink: Bool
        var canShare: Bool
        /// Folders, but not the top one: opens Share with… for people on this server.
        var canShareWith: Bool
        var canRename: Bool
        var canDelete: Bool
    }

    struct FolderInfo: Encodable {
        var id: UUID
        var name: String
        var canWrite: Bool
        var canShareWith = false
    }

    struct BrowseContext: Encodable {
        var title: String
        var section = "files"
        var user: Web.ShellUser
        var crumbs: [Web.Crumb]
        var folder: FolderInfo
        var summary: String
        var items: [Row]
        var query: String?
        var isSearch = false
    }

    static func row(_ dto: ItemDTO, timeZone: String) -> Row {
        Row(
            id: dto.id,
            name: dto.name,
            href: "/browse/\(dto.id.uuidString)",
            icon: Web.icon(dto.kind, name: dto.name),
            thumb: dto.kind == .file && Web.hasThumbnail(dto.name) ? "/view/\(dto.id.uuidString)" : nil,
            meta: Web.meta(dto.kind, name: dto.name, size: dto.size),
            modified: Web.date(dto.modifiedAt, timeZone: timeZone),
            size: dto.kind == .folder ? "—" : Web.size(dto.size),
            isFile: dto.kind == .file,
            isShared: dto.isShared,
            hasLink: dto.hasActiveLink,
            canShare: dto.capabilities.canShare,
            canShareWith: Self.canShareWith(dto),
            canRename: dto.capabilities.canRename && dto.parentID != nil,
            canDelete: dto.capabilities.canDelete && dto.parentID != nil,
        )
    }

    static func canShareWith(_ dto: ItemDTO) -> Bool {
        dto.kind == .folder && dto.capabilities.canShare && dto.parentID != nil
    }

    /// The folders above an item, for the breadcrumb trail, as this user sees them.
    static func crumbs(for dto: ItemDTO, userID: UUID, req: Request) async throws -> [Web.Crumb] {
        var crumbs: [Web.Crumb] = []
        var parentID = dto.parentID
        while let id = parentID, crumbs.count < 50 {
            let (parent, _) = try await req.store.item(id, for: userID)
            let parentDTO = try await req.store.dto(parent, for: userID)
            crumbs.insert(Web.Crumb(id: id, name: parentDTO.parentID == nil ? "My Attic" : parentDTO.name), at: 0)
            parentID = parentDTO.parentID
        }
        return crumbs
    }

    @Sendable
    func browseRoot(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        guard let root = user.rootItemID else { throw Abort(.notFound) }
        return try await self.render(root, context: context, user: user, req: req)
    }

    @Sendable
    func browse(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let user = try await req.accounts.userDTO(context.user)
        return try await self.render(id, context: context, user: user, req: req)
    }

    private func render(_ id: UUID, context: AuthContext, user: UserDTO, req: Request) async throws -> Response {
        let settings = try await req.settings.current()
        let (item, _) = try await req.store.item(id, for: context.userID)
        let dto = try await req.store.dto(item, for: context.userID)
        let crumbs = try await Self.crumbs(for: dto, userID: context.userID, req: req)

        if dto.kind != .folder {
            return try await FileDetail.render(dto, record: item, crumbs: crumbs, user: user, context: context, req: req)
        }
        var children: [ItemDTO] = []
        var cursor: String?
        repeat {
            let page = try await ItemsController().children(req: Self.childRequest(req, id: id, cursor: cursor))
            children += page.items
            cursor = page.nextCursor
        } while cursor != nil && children.count < 5000
        children.sort { ($0.kind == .folder ? 0 : 1, $0.name.lowercased()) < ($1.kind == .folder ? 0 : 1, $1.name.lowercased()) }
        let total = children.reduce(0) { $0 + ($1.kind == .file ? $1.size : 0) }
        return try await req.view.render("browse", BrowseContext(
            title: "\(dto.parentID == nil ? "My Attic" : dto.name) – Attic",
            user: Web.shellUser(user),
            crumbs: crumbs,
            folder: FolderInfo(id: dto.id, name: dto.parentID == nil ? "My Attic" : dto.name, canWrite: dto.capabilities.canWrite,
                               canShareWith: Self.canShareWith(dto)),
            summary: "\(children.count) items · \(Web.size(total))",
            items: children.map { Self.row($0, timeZone: settings.timeZone) },
        )).encodeResponse(for: req)
    }

    /// Reuses the API's listing, which also adds shared folders to the top level.
    private static func childRequest(_ req: Request, id: UUID, cursor: String?) -> Request {
        let child = Request(application: req.application, method: .GET, url: URI(path: "/"), on: req.eventLoop)
        child.authContext = req.authContext
        child.parameters.set("itemID", to: id.uuidString)
        if let cursor { try? child.query.encode(["cursor": cursor, "limit": "1000"]) } else { try? child.query.encode(["limit": "1000"]) }
        return child
    }

    @Sendable
    func download(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        guard item.kind == .file else { throw Abort(.badRequest) }
        if let version = req.query[Int64.self, at: "version"], version != item.contentVersion {
            guard try await VersionRecord.query(on: req.db).filter(\.$itemID == id).filter(\.$contentVersion == version).first() != nil
            else { throw Abort(.notFound) }
            return try await Web.stream(req.store.versionPath(id, version), name: item.name, inline: false, req: req)
        }
        return try await Web.stream(req.store.path(of: item), name: item.name, inline: false, req: req)
    }

    /// The file itself for the preview on its page: shown, never downloaded.
    @Sendable
    func view(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        guard item.kind == .file else { throw Abort(.badRequest) }
        return try await Web.stream(req.store.path(of: item), name: item.name, inline: true, req: req)
    }

    @Sendable
    func search(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let text = req.query[String.self, at: "q"] ?? ""
        let items = try await req.store.search(SearchQuery(text: text), for: context.userID)
        let dtos = try await req.store.dtos(items, for: context.userID)
        return try await req.view.render("browse", BrowseContext(
            title: "Search – Attic",
            user: Web.shellUser(user),
            crumbs: [Web.Crumb(id: user.rootItemID, name: "My Attic")],
            folder: FolderInfo(id: user.rootItemID ?? UUID(), name: "Search for “\(text)”", canWrite: false),
            summary: "\(dtos.count) results",
            items: dtos.map { Self.row($0, timeZone: settings.timeZone) },
            query: text,
            isSearch: true,
        ))
    }

    // MARK: Links and trash

    struct ListAction: Encodable {
        var kind = "item"
        var name: String
        var title: String
        var id: UUID
        var label: String
        var style = ""
        var admin = false
        var extra: String?
    }

    struct ListRow: Encodable {
        var cells: [String]
        var actions: [ListAction]
        var href: String?
        /// A bar under one cell, such as quota use on the People list.
        var meter: Meter?
    }

    struct Meter: Encodable {
        var column: Int
        var percent: Int
        /// normal, warning, critical or full: the quota warning levels.
        var level: String

        static func quota(used: Int64, of quota: Int64?, column: Int) -> Meter? {
            guard let quota, quota > 0 else { return nil }
            let fraction = Double(used) / Double(quota)
            return Meter(column: column, percent: min(100, Int((fraction * 100).rounded())), level: QuotaLevel(fraction: fraction).rawValue)
        }
    }

    struct ListContext: Encodable {
        var title: String
        var section: String
        var user: Web.ShellUser
        var heading: String
        var lede: String
        var columns: [String]
        var rows: [ListRow]
        var empty: String
    }

    static func linkSummary(_ link: ShareLinkDTO) -> String {
        var parts = [link.kind == .private ? "Private" : "Public"]
        if let expires = link.expiresAt { parts.append("expires \(Web.day(expires))") }
        if link.hasPassword { parts.append("password") }
        parts.append("opened \(link.downloadCount) times")
        if link.isHomeOnly { parts.append("works at home only") }
        return parts.joined(separator: " · ")
    }

    @Sendable
    func links(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$createdBy == context.userID)
            .filter(\.$revokedAt == nil)
            .sort(\.$createdAt, .descending)
            .all()
            .filter { $0.isActive() }
        let dtos = try await req.sharing.dtos(links)
        return try await req.view.render("list", ListContext(
            title: "Links – Attic",
            section: "links",
            user: Web.shellUser(user),
            heading: "Links",
            lede: "Links you've shared. Revoking one stops it working at once.",
            columns: ["Item", "Link", "Details"],
            rows: dtos.map { link in
                ListRow(
                    cells: [link.itemName, link.url.absoluteString, Self.linkSummary(link)],
                    actions: [ListAction(name: "revoke-link", title: "Revoke", id: link.id, label: link.itemName, style: "danger")],
                    href: "/browse/\(link.itemID.uuidString)",
                )
            },
            empty: "You haven't shared any links.",
        ))
    }

    @Sendable
    func trash(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let entries = try await req.store.trashEntries(for: context.userID)
        return try await req.view.render("list", ListContext(
            title: "Trash – Attic",
            section: "trash",
            user: Web.shellUser(user),
            heading: "Trash",
            lede: "Deleted items stay here for \(settings.trashDays) days and still count toward your storage.",
            columns: ["Name", "Deleted", "Size"],
            rows: try entries.map { entry in
                let id = try entry.requireID()
                return ListRow(
                    cells: [entry.name, entry.deletedAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "", entry.kind == .folder ? "—" : Web.size(entry.size)],
                    actions: [
                        ListAction(name: "restore", title: "Restore", id: id, label: entry.name),
                        ListAction(name: "purge", title: "Delete Now", id: id, label: entry.name, style: "danger"),
                    ],
                )
            },
            empty: "The trash is empty.",
        ))
    }
}

/// A file's own page: download, links and versions.
enum FileDetail {
    struct Item: Encodable {
        var id: UUID
        var name: String
        var size: String
        var modified: String
        var canShare: Bool
        var canRename: Bool
        var canDelete: Bool
        var canWrite: Bool
    }

    struct Link: Encodable {
        var id: UUID
        var url: String
        var summary: String
    }

    struct Version: Encodable {
        var number: Int64
        var date: String
        var size: String
    }

    struct Context: Encodable {
        var title: String
        var section = "files"
        var user: Web.ShellUser
        var crumbs: [Web.Crumb]
        var item: Item
        var preview: FilePreview
        var links: [Link]
        var versions: [Version]
        var backHref: String
    }

    static func render(_ dto: ItemDTO, record: ItemRecord, crumbs: [Web.Crumb], user: UserDTO, context: AuthContext, req: Request) async throws -> Response {
        let settings = try await req.settings.current()
        let links = try await ShareLinkRecord.query(on: req.db)
            .filter(\.$itemID == dto.id)
            .filter(\.$revokedAt == nil)
            .all()
            .filter { $0.isActive() }
        let versions = try await req.store.versions(of: dto.id, for: context.userID)
        return try await req.view.render("file", Context(
            title: "\(dto.name) – Attic",
            user: Web.shellUser(user),
            crumbs: crumbs,
            item: Item(
                id: dto.id,
                name: dto.name,
                size: Web.size(dto.size),
                modified: Web.date(dto.modifiedAt, timeZone: settings.timeZone),
                canShare: dto.capabilities.canShare,
                canRename: dto.capabilities.canRename,
                canDelete: dto.capabilities.canDelete,
                canWrite: dto.capabilities.canWrite,
            ),
            preview: FilePreview.make(
                name: dto.name,
                size: dto.size,
                createdAt: dto.createdAt,
                modifiedAt: dto.modifiedAt,
                contentHash: dto.contentHash,
                path: req.store.path(of: record),
                inlineHref: "/view/\(dto.id.uuidString)",
                downloadHref: "/download/\(dto.id.uuidString)",
                timeZone: settings.timeZone,
                extra: versions.isEmpty ? [] : [FilePreview.Detail(label: "Versions", value: "\(versions.count + 1)")],
            ),
            links: req.sharing.dtos(links).map { Link(id: $0.id, url: $0.url.absoluteString, summary: WebController.linkSummary($0)) },
            versions: versions.map { Version(number: $0.contentVersion, date: Web.date($0.createdAt, timeZone: settings.timeZone), size: Web.size($0.size)) },
            backHref: crumbs.last?.id.map { "/browse/\($0.uuidString)" } ?? "/browse",
        )).encodeResponse(for: req)
    }
}
