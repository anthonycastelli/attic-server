import AtticAPI
import Fluent
import Vapor

/// The signed-in web pages: sign-in, the file browser, links and trash.
struct WebController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get(use: self.home)
        routes.get("login", use: self.loginPage)
        routes.post("login", use: self.login)
        routes.get("login", "code", use: self.codePage)
        routes.post("login", "code", use: self.submitCode)
        routes.post("logout", use: self.logout)
        routes.get("browse", use: self.browseRoot)
        routes.get("browse", ":itemID", use: self.browse)
        routes.get("item", ":itemID", use: self.browse)
        routes.get("download", ":itemID", use: self.download)
        routes.get("view", ":itemID", use: self.view)
        routes.get("thumb", ":itemID", use: self.thumb)
        routes.get("peaks", ":itemID", use: self.peaks)
        routes.get("search", use: self.search)
        routes.get("links", use: self.links)
        routes.get("trash", use: self.trash)
        routes.get("deleted", ":itemID", use: self.deleted)
        routes.get("rewind", ":itemID", use: self.rewind)
        routes.get("starred", use: self.starred)
        routes.get("recent", use: self.recent)
        routes.get("activity", use: self.activity)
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
        /// Google and Apple buttons, when the owner set them up.
        var appleOnWeb = false
        var google = false
        /// `next`, ready to go in a query string.
        var nextQuery = "%2Fbrowse"
        /// Remember me starts ticked.
        var remember = true
        /// A share link that needs a sign-in sends people here, so apps drawing a preview of
        /// it see this page: it gets the generic private-link card.
        var og: LinkPreview.OpenGraph?

        init(serverName: String, next: String, username: String, error: String? = nil, settings: ServerSettings? = nil) {
            self.serverName = serverName
            self.next = next
            self.username = username
            self.error = error
            self.nextQuery = next.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "%2Fbrowse"
            if let availability = settings?.signInAvailability {
                self.appleOnWeb = availability.appleOnWeb
                self.google = availability.google
            }
        }
    }

    /// The web session is the device's refresh token, kept in an HttpOnly cookie.
    static func setSession(_ tokens: TokenResponse, remember: Bool, on response: Response, req: Request) {
        self.setSession(token: tokens.refreshToken, remember: remember, on: response, req: req)
    }

    /// Without Remember me the cookie has no expiry, so it goes when the browser quits. The
    /// cookie says which it is, so a visit can renew a remembered one and leave the other.
    static let sessionOnlyPrefix = "s."

    static func session(fromCookie value: String) -> (token: String, remember: Bool) {
        value.hasPrefix(self.sessionOnlyPrefix)
            ? (String(value.dropFirst(self.sessionOnlyPrefix.count)), false)
            : (value, true)
    }

    /// How long a web session lasts without being used. Each visit starts it over, so
    /// someone who uses Attic stays signed in until they sign out or the device is removed.
    static let sessionLifetime: TimeInterval = 180 * 86400

    static func setSession(token: String, remember: Bool, on response: Response, req: Request) {
        response.cookies[AuthenticateMiddleware.sessionCookie(for: req)] = HTTPCookies.Value(
            string: remember ? token : self.sessionOnlyPrefix + token,
            expires: remember ? Date().addingTimeInterval(self.sessionLifetime) : nil,
            maxAge: remember ? Int(self.sessionLifetime) : nil,
            path: "/",
            isSecure: Web.isHTTPS(req),
            isHTTPOnly: true,
            sameSite: .lax,
        )
    }

    struct LoginForm: Content {
        var username: String
        var password: String
        var next: String?
        /// The Remember me checkbox: "on" when ticked, missing when not.
        var remember: String?
    }

    /// Holds a sign-in waiting for its code, between the sign-in page and the code page.
    static let pendingCookie = "attic_code"
    static let securePendingCookie = "__Secure-attic_code"

    /// Kept apart by scheme like the session cookie, for the same reason.
    static func pendingCookie(for req: Request) -> String {
        Web.isHTTPS(req) ? self.securePendingCookie : self.pendingCookie
    }

    /// Sends the browser to the code page, a page of its own so password managers fill
    /// the one-time code there.
    static func askForCode(_ pending: String, req: Request) -> Response {
        let response = req.redirect(to: "/login/code")
        response.cookies[Self.pendingCookie(for: req)] = HTTPCookies.Value(
            string: pending, maxAge: Int(SignInTickets.codeLifetime), path: "/login",
            isSecure: Web.isHTTPS(req), isHTTPOnly: true, sameSite: .lax,
        )
        return response
    }

    /// Sign-in pages aren't kept: Back after signing in asks the server again, which sends
    /// someone already signed in on to where they were going.
    static func uncached(_ response: Response) -> Response {
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }

    /// Only same-site paths, so the sign-in page can't be used to bounce people elsewhere.
    static func safeNext(_ next: String?) -> String {
        guard let next, next.hasPrefix("/"), !next.hasPrefix("//"), !next.hasPrefix("/\\") else { return "/browse" }
        return next
    }

    @Sendable
    func loginPage(req: Request) async throws -> Response {
        let next = Self.safeNext(req.query[String.self, at: "next"])
        if req.authContext != nil { return Self.uncached(req.redirect(to: next)) }
        let settings = try await req.settings.current()
        var context = LoginContext(serverName: settings.name, next: next, username: "", settings: settings)
        if let token = Self.shareToken(inPath: next) {
            context.og = LinkPreview.privateTags(token: token, base: LinkPreview.baseURL(settings, req: req), needsSignIn: true)
        }
        return try await Self.uncached(req.view.render("login", context).encodeResponse(for: req))
    }

    /// The link's token when `next` is a share page: `/files/<token>` or a page under it.
    static func shareToken(inPath path: String) -> String? {
        let parts = path.split(separator: "?").first?.split(separator: "/") ?? []
        guard parts.count >= 2, parts[0] == "files",
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return String(parts[1])
    }

    @Sendable
    func login(req: Request) async throws -> Response {
        let form = try req.content.decode(LoginForm.self)
        let settings = try await req.settings.current()
        let remember = form.remember != nil
        var context = LoginContext(serverName: settings.name, next: Self.safeNext(form.next), username: form.username,
                                   settings: settings)
        context.remember = remember
        do {
            let tokens = try await req.accounts.login(
                LoginRequest(username: form.username, password: form.password, deviceName: Self.deviceName(req),
                             platform: .web, totpCode: nil),
                ip: req.clientIP,
            )
            let response = req.redirect(to: context.next)
            Self.setSession(tokens, remember: remember, on: response, req: req)
            return response
        } catch let error as AtticError where error.code == .twoFactorRequired {
            // Two-factor is asked for only once the password is right.
            guard let user = try await UserRecord.query(on: req.db)
                .filter(\.$username == Accounts.normalizedUsername(form.username)).first()
            else { throw error }
            let pending = try await req.application.signInTickets.holdForTwoFactor(
                .password(userID: user.requireID()), next: context.next, remember: remember)
            return Self.askForCode(pending, req: req)
        } catch let error as AtticError {
            context.error = error.reason
            return try await Self.uncached(req.view.render("login", context).encodeResponse(status: .unauthorized, for: req))
        }
    }

    static func deviceName(_ req: Request) -> String {
        req.headers.first(name: .userAgent).map(Self.browserName) ?? "Web browser"
    }

    // MARK: Two-factor code

    struct CodeContext: Encodable {
        var title = "Two-Factor Code – Attic"
        var serverName: String
        var error: String?
    }

    struct CodeForm: Content {
        var code: String
    }

    /// A code form that arrives again after it already signed in gets the same session.
    static func alreadyFinished(_ pending: String?, req: Request) async -> Response? {
        guard let pending, let done = await req.application.signInTickets.finishedTwoFactor(pending) else { return nil }
        let response = req.redirect(to: done.next)
        Self.setSession(token: done.refreshToken, remember: done.remember, on: response, req: req)
        return response
    }

    @Sendable
    func codePage(req: Request) async throws -> Response {
        if let response = await Self.alreadyFinished(req.cookies[Self.pendingCookie(for: req)]?.string, req: req) { return response }
        guard let pending = req.cookies[Self.pendingCookie(for: req)]?.string,
              await req.application.signInTickets.isPending(pending)
        else { return Self.uncached(req.redirect(to: req.authContext == nil ? "/login" : "/browse")) }
        let settings = try await req.settings.current()
        return try await Self.uncached(req.view.render("login-code", CodeContext(serverName: settings.name))
            .encodeResponse(for: req))
    }

    @Sendable
    func submitCode(req: Request) async throws -> Response {
        let form = try req.content.decode(CodeForm.self)
        let settings = try await req.settings.current()
        if let response = await Self.alreadyFinished(req.cookies[Self.pendingCookie(for: req)]?.string, req: req) { return response }
        guard let pending = req.cookies[Self.pendingCookie(for: req)]?.string,
              let entry = await req.application.signInTickets.pendingTwoFactor(pending)
        else {
            return try await Self.uncached(req.view.render("login", LoginContext(
                serverName: settings.name, next: "/browse", username: "",
                error: "That sign-in has expired. Sign in again.", settings: settings,
            )).encodeResponse(status: .unauthorized, for: req))
        }
        let code = form.code.filter { !$0.isWhitespace }
        do {
            let tokens: TokenResponse
            switch entry.who {
            case let .password(userID):
                tokens = try await req.accounts.finishPasswordSignIn(
                    userID: userID, code: code, deviceName: Self.deviceName(req), platform: .web, ip: req.clientIP)
            case let .identity(identityID):
                guard let record = try await IdentityRecord.query(on: req.db).filter(\.$id == identityID).with(\.$user).first()
                else { throw AtticError.unauthenticated }
                tokens = try await req.accounts.signIn(identity: record, totpCode: code, deviceName: Self.deviceName(req),
                                                       platform: .web, ip: req.clientIP)
            }
            await req.application.signInTickets.finishPending(pending, refreshToken: tokens.refreshToken)
            let response = req.redirect(to: entry.next)
            Self.setSession(tokens, remember: entry.remember, on: response, req: req)
            return response
        } catch let error as AtticError {
            return try await Self.uncached(req.view.render("login-code", CodeContext(serverName: settings.name, error: error.reason))
                .encodeResponse(status: .unauthorized, for: req))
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
        for name in [AuthenticateMiddleware.sessionCookie(for: req), AuthenticateMiddleware.legacySessionCookie] {
            response.cookies[name] = HTTPCookies.Value(string: "", expires: Date(timeIntervalSince1970: 0), maxAge: 0, path: "/",
                                                       isSecure: Web.isHTTPS(req))
        }
        return response
    }

    // MARK: Browsing

    struct Row: Encodable {
        var id: UUID
        var name: String
        var href: String
        var icon: String
        var thumb: String?
        /// The bigger picture for grid tiles.
        var cover: String?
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
        var isStarred = false
    }

    struct FolderInfo: Encodable {
        var id: UUID
        var name: String
        var canWrite: Bool
        var canShareWith = false
        /// A file request needs a folder below the top one, and permission to make links.
        var canRequestFiles = false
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
            thumb: Self.thumb(dto, size: .small),
            cover: Self.thumb(dto, size: .large),
            meta: dto.snippet.map { "…\($0)…" } ?? Web.meta(dto.kind, name: dto.name, size: dto.size),
            modified: Web.date(dto.modifiedAt, timeZone: timeZone),
            size: dto.kind == .folder ? "—" : Web.size(dto.size),
            isFile: dto.kind == .file,
            isShared: dto.isShared,
            hasLink: dto.hasActiveLink,
            canShare: dto.capabilities.canShare,
            canShareWith: Self.canShareWith(dto),
            canRename: dto.capabilities.canRename && dto.parentID != nil,
            canDelete: dto.capabilities.canDelete && dto.parentID != nil,
            isStarred: dto.isStarred ?? false,
        )
    }

    /// Where a file's picture comes from: a drawn thumbnail when the server can draw one,
    /// else the file itself for the image types browsers show.
    static func thumb(_ dto: ItemDTO, size: ThumbnailSize) -> String? {
        guard dto.kind == .file else { return nil }
        if Thumbnails.canDraw(dto.name), Thumbnails.toolsInstalled {
            return "/thumb/\(dto.id.uuidString)?size=\(size.rawValue)&v=\(dto.contentVersion)"
        }
        return Web.hasThumbnail(dto.name) ? "/view/\(dto.id.uuidString)" : nil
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
                               canShareWith: Self.canShareWith(dto),
                               canRequestFiles: dto.parentID != nil && dto.capabilities.canShare && dto.capabilities.canWrite),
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

    /// A small picture of the file for list rows and grid tiles.
    @Sendable
    func thumb(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        return try await Thumbnails.response(for: item, req: req)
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

    /// The waveform the audio player draws, so it needn't download the file to draw it.
    @Sendable
    func peaks(req: Request) async throws -> Response {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let (item, _) = try await req.store.item(id, for: context.userID)
        return try await AudioPeaks.response(for: item, req: req)
    }

    @Sendable
    func search(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let text = req.query[String.self, at: "q"] ?? ""
        let hits = try await req.store.searchHits(SearchQuery(text: text), for: context.userID)
        var dtos = try await req.store.dtos(hits.map(\.item), for: context.userID)
        let snippets = Dictionary(hits.compactMap { hit in hit.item.id.map { ($0, hit.snippet) } }) { first, _ in first }
        for index in dtos.indices { dtos[index].snippet = snippets[dtos[index].id] ?? nil }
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

    // MARK: Starred, Recent and Activity

    /// Starred and Recent are lists of items like search results.
    private func itemList(_ req: Request, section: String, heading: String, empty: String,
                          load: (UUID) async throws -> [ItemRecord]) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let dtos = try await req.store.dtos(load(context.userID), for: context.userID)
        return try await req.view.render("browse", BrowseContext(
            title: "\(heading) – Attic",
            section: section,
            user: Web.shellUser(user),
            crumbs: [],
            folder: FolderInfo(id: user.rootItemID ?? UUID(), name: heading, canWrite: false),
            summary: dtos.isEmpty ? empty : Self.count(dtos.count, "item", "items"),
            items: dtos.map { Self.row($0, timeZone: settings.timeZone) },
            isSearch: true,
        ))
    }

    @Sendable
    func starred(req: Request) async throws -> View {
        try await self.itemList(req, section: "starred", heading: "Starred",
                                empty: "Star files and folders to keep them here.") { userID in
            try await req.store.starred(for: userID)
        }
    }

    @Sendable
    func recent(req: Request) async throws -> View {
        try await self.itemList(req, section: "recent", heading: "Recent",
                                empty: "Files you and others change show up here.") { userID in
            try await req.store.recent(for: userID)
        }
    }

    /// Notifications, newest first. Opening the page marks them read.
    @Sendable
    func activity(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let page = try await req.store.notifications(for: context.userID)
        try await req.store.markNotificationsRead(nil, for: context.userID)
        return try await req.view.render("list", ListContext(
            title: "Activity – Attic",
            section: "activity",
            user: Web.shellUser(user),
            heading: "Activity",
            lede: "What others did in your shared folders, comments, and files sent through your file requests.",
            columns: ["", "When"],
            rows: page.notifications.map { note in
                ListRow(
                    cells: [(note.readAt == nil ? "● " : "") + note.text, Web.date(note.createdAt, timeZone: settings.timeZone)],
                    actions: [],
                    href: note.itemID.map { "/browse/\($0.uuidString)" },
                )
            },
            empty: "Nothing yet. When someone adds files to a folder you share, comments, or sends files to your file request, it shows up here.",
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
        var parts: [String] = []
        if link.isFileRequest == true {
            parts.append("File request")
            parts.append(Self.count(link.uploadCount ?? 0, "file", "files") + " received")
        } else {
            parts.append(link.kind == .private ? "Private" : "Public")
        }
        if let expires = link.expiresAt { parts.append("expires \(Web.day(expires))") }
        if link.hasPassword { parts.append("password") }
        if let views = link.viewCount {
            var opened = "opened " + Self.count(views, "time", "times")
            if let last = link.lastViewedAt {
                opened += ", last \(Web.relative(last))"
                if let country = link.lastViewedCountry, let name = Locale(identifier: "en_US").localizedString(forRegionCode: country) {
                    opened += " from \(name)"
                }
            }
            parts.append(opened)
        }
        if link.isFileRequest != true {
            if !link.allowDownload {
                parts.append("view only")
            } else if let max = link.maxDownloads {
                parts.append("\(link.downloadCount) of \(max) downloads")
            } else {
                parts.append(Self.count(link.downloadCount, "download", "downloads"))
            }
        }
        if link.isHomeOnly { parts.append("works at home only") }
        return parts.joined(separator: " · ")
    }

    static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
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

    /// What was deleted from one folder, to restore in place.
    @Sendable
    func deleted(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let (folder, _) = try await req.store.item(id, for: context.userID)
        let name = folder.parentID == nil ? "My Attic" : folder.name
        let entries = try await req.store.deletedItems(in: id, for: context.userID)
        return try await req.view.render("list", ListContext(
            title: "Deleted from \(name) – Attic",
            section: "files",
            user: Web.shellUser(user),
            heading: "Deleted from \(name)",
            lede: "Restore puts an item back in \(name). Deleted items stay in the trash for \(settings.trashDays) days.",
            columns: ["Name", "Deleted", "Size"],
            rows: try entries.map { entry in
                let entryID = try entry.requireID()
                return ListRow(
                    cells: [entry.name, entry.deletedAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "",
                            entry.kind == .folder ? "—" : Web.size(entry.size)],
                    actions: [ListAction(name: "restore", title: "Restore", id: entryID, label: entry.name)],
                )
            },
            empty: "Nothing deleted from this folder is still in the trash.",
        ))
    }

    struct RewindContext: Encodable {
        var title: String
        var section = "files"
        var user: Web.ShellUser
        var folder: FolderInfo
        var crumbs: [Web.Crumb]
        var trashDays: Int
    }

    /// Picks a time to put a folder back to, previews the changes, then makes them.
    @Sendable
    func rewind(req: Request) async throws -> View {
        let context = try Web.requireUser(req)
        guard let id = req.parameters.get("itemID", as: UUID.self) else { throw Abort(.notFound) }
        let user = try await req.accounts.userDTO(context.user)
        let settings = try await req.settings.current()
        let dto = try await req.store.dto(req.store.item(id, for: context.userID).0, for: context.userID)
        guard dto.kind == .folder, dto.capabilities.canWrite else { throw Abort(.notFound) }
        let name = dto.parentID == nil ? "My Attic" : dto.name
        var crumbs = try await Self.crumbs(for: dto, userID: context.userID, req: req)
        crumbs.append(Web.Crumb(id: dto.id, name: name))
        return try await req.view.render("rewind", RewindContext(
            title: "Rewind \(name) – Attic",
            user: Web.shellUser(user),
            folder: FolderInfo(id: dto.id, name: name, canWrite: true),
            crumbs: crumbs,
            trashDays: settings.trashDays,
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

    struct Comment: Encodable {
        var id: UUID
        var author: String
        var initials: String
        var when: String
        var body: String
        var canDelete: Bool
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
        var comments: [Comment]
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
        let comments = try await req.store.comments(on: dto.id, for: context.userID)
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
                path: req.store.path(of: record),
                inlineHref: "/view/\(dto.id.uuidString)",
                downloadHref: "/download/\(dto.id.uuidString)",
                timeZone: settings.timeZone,
                extra: versions.isEmpty ? [] : [FilePreview.Detail(label: "Versions", value: "\(versions.count + 1)")],
            ),
            links: req.sharing.dtos(links).map { Link(id: $0.id, url: $0.url.absoluteString, summary: WebController.linkSummary($0)) },
            comments: comments.map { comment in
                Comment(id: comment.id, author: comment.authorName, initials: Web.initials(comment.authorName),
                        when: Web.relative(comment.createdAt), body: comment.body, canDelete: comment.canDelete)
            },
            versions: versions.map { Version(number: $0.contentVersion, date: Web.date($0.createdAt, timeZone: settings.timeZone), size: Web.size($0.size)) },
            backHref: crumbs.last?.id.map { "/browse/\($0.uuidString)" } ?? "/browse",
        )).encodeResponse(for: req)
    }
}
