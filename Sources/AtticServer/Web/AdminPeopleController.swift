import AtticAPI
import Fluent
import Vapor

/// Server › People as pages: the list, adding someone, one person's details, their invite or
/// sign-in code, and deleting them. Every change is a plain form post, so nothing here
/// needs a browser dialog.
struct AdminPeopleController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let people = routes.grouped("server", "people")
        people.get("new", use: self.newPage)
        people.post("new", use: self.create)
        people.get(":userID", use: self.personPage)
        people.post(":userID", use: self.save)
        people.post(":userID", "code", use: self.newCode)
        people.post(":userID", "status", use: self.setStatus)
        people.post(":userID", "devices", ":deviceID", "sign-out", use: self.signOutDevice)
        people.post(":userID", "devices", "sign-out", use: self.signOutAllDevices)
        people.get(":userID", "delete", use: self.deletePage)
        people.post(":userID", "delete", use: self.delete)
    }

    static func looksLikeEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
            && !text.contains(" ") && text.count <= 254
    }

    static func sameSite(_ req: Request) throws {
        if let site = req.headers.first(name: "Sec-Fetch-Site"), site == "cross-site" { throw Abort(.forbidden) }
    }

    func admin(_ req: Request) async throws -> (AuthContext, UserDTO, ServerSettings) {
        try await AdminWebController().requireAdmin(req)
    }

    func person(_ req: Request) async throws -> UserRecord {
        guard let id = req.parameters.get("userID", as: UUID.self), let person = try await UserRecord.find(id, on: req.db) else {
            throw Abort(.notFound)
        }
        return person
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    // MARK: - What an admin may do to someone

    struct Permissions: Encodable {
        var edit: Bool
        var changeRole: Bool
        var setPassword: Bool
        var newCode: Bool
        var turnOff: Bool
        var delete: Bool
        var isMe: Bool
    }

    static func permissions(me: UserRecord, person: UserRecord) -> Permissions {
        let isMe = me.id == person.id
        let iAmOwner = me.role == .owner
        return Permissions(
            edit: person.role != .owner || iAmOwner,
            changeRole: iAmOwner && person.role != .owner,
            setPassword: !isMe && (person.role == .member || person.role == .guest || iAmOwner),
            newCode: person.role != .owner,
            turnOff: person.role != .owner && !isMe,
            delete: person.role != .owner && !isMe,
            isMe: isMe,
        )
    }

    // MARK: - Shared pieces

    struct QuotaChoice: Encodable {
        /// `default`, `custom` or `none`.
        var mode: String
        var gb: String
        var defaultLabel: String?
    }

    static func gbString(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1e9
        return gb == gb.rounded() ? String(Int(gb)) : String(format: "%.1f", gb)
    }

    static func quotaChoice(_ quota: Int64?, defaultQuota: Int64?) -> QuotaChoice {
        let label = defaultQuota.map { Web.size($0) }
        guard let quota else { return QuotaChoice(mode: "none", gb: defaultQuota.map(gbString) ?? "50", defaultLabel: label) }
        if quota == defaultQuota { return QuotaChoice(mode: "default", gb: gbString(quota), defaultLabel: label) }
        return QuotaChoice(mode: "custom", gb: gbString(quota), defaultLabel: label)
    }

    /// Reads the storage choice from a form. Throws a field error for a bad number.
    static func quota(mode: String?, gb: String?, defaultQuota: Int64?) throws -> Int64? {
        switch mode ?? "default" {
        case "none": return nil
        case "custom":
            let text = (gb ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            guard let value = Double(text), value > 0, value < 1_000_000 else {
                throw FieldError(field: "quotaGB", message: "Enter a storage limit in GB, like 50 or 0.5.")
            }
            return Int64((value * 1e9).rounded())
        default: return defaultQuota
        }
    }

    struct FieldError: Error {
        var field: String
        var message: String
    }

    // MARK: - People list

    struct PersonRow: Encodable {
        var id: UUID
        var name: String
        var username: String
        var initials: String
        var email: String?
        var role: String
        var roleLabel: String
        var status: String
        var statusLabel: String?
        var usage: String
        var meter: WebController.Meter?
        var devices: Int
        var lastActive: String
        var isMe: Bool
    }

    struct PeopleContext: Encodable {
        var title: String
        var section = "admin"
        var tab = "people"
        var user: Web.ShellUser
        var stats: [AdminWebController.Stat]
        var notice: String?
        var people: [PersonRow]
        var counts: [String: Int]
    }

    static func roleLabel(_ role: UserRole) -> String { role.rawValue.capitalized }

    static func statusLabel(_ status: UserStatus) -> String? {
        switch status {
        case .active: nil
        case .invited: "Invited"
        case .disabled: "Turned off"
        }
    }

    /// Server › People, the console's first page.
    func peoplePage(req: Request) async throws -> View {
        let (context, me, settings) = try await self.admin(req)
        let users = try await UserRecord.query(on: req.db).all()
            .sorted { ($0.role > $1.role) || ($0.role == $1.role && $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending) }
        let devices = try await DeviceRecord.query(on: req.db).filter(\.$revokedAt == nil).all()
        let links = try await ShareLinkRecord.query(on: req.db).filter(\.$revokedAt == nil).all().filter { $0.isActive() }
        let report = try await req.store.storageReport()

        var notice: String?
        if let deleted = req.query[String.self, at: "deleted"] { notice = "\(deleted)'s account is deleted. Their files are kept for 30 days." }
        var rows: [PersonRow] = []
        for user in users {
            let dto = try await req.accounts.userDTO(user)
            let id = try user.requireID()
            if notice == nil, dto.quotaLevel != .normal, let quota = dto.quotaBytes, let fraction = dto.quotaFraction {
                notice = "\(dto.displayName) is at \(Int(fraction * 100))% of a \(Web.size(quota)) quota."
            }
            rows.append(PersonRow(
                id: id,
                name: dto.displayName,
                username: dto.username,
                initials: Web.initials(dto.displayName),
                email: dto.email,
                role: dto.role.rawValue,
                roleLabel: Self.roleLabel(dto.role),
                status: dto.status.rawValue,
                statusLabel: Self.statusLabel(dto.status),
                usage: dto.quotaBytes.map { "\(Web.size(dto.usedBytes)) of \(Web.size($0))" } ?? "\(Web.size(dto.usedBytes)) · No limit",
                meter: .quota(used: dto.usedBytes, of: dto.quotaBytes, column: 0),
                devices: devices.filter { $0.$user.id == id && $0.platform != .web }.count,
                lastActive: dto.lastSeenAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Never",
                isMe: id == context.userID,
            ))
        }
        let total = max(report.volumeTotalBytes, 1)
        return try await req.view.render("admin-people", PeopleContext(
            title: "People – Attic server",
            user: Web.shellUser(me),
            stats: [
                AdminWebController.Stat(label: "People", value: "\(users.count)",
                                        detail: "\(users.filter { $0.status == .invited }.count) invited · \(users.filter { $0.status == .disabled }.count) turned off"),
                AdminWebController.Stat(label: "Storage used", value: String(format: "%.1f%%", Double(report.atticUsedBytes) / Double(total) * 100),
                                        detail: "\(Web.size(report.atticUsedBytes)) of \(Web.size(report.volumeTotalBytes))"),
                AdminWebController.Stat(label: "Devices syncing", value: "\(devices.filter { $0.platform == .macOS || $0.platform == .iOS }.count)", detail: "Macs, iPhones and iPads"),
                AdminWebController.Stat(label: "Active share links", value: "\(links.count)", detail: "Across everyone"),
            ],
            notice: notice,
            people: rows,
            counts: [
                "all": rows.count,
                "admins": rows.filter { $0.role == "admin" || $0.role == "owner" }.count,
                "invited": rows.filter { $0.status == "invited" }.count,
                "disabled": rows.filter { $0.status == "disabled" }.count,
            ],
        ))
    }

    // MARK: - Adding someone

    struct NewForm: Content {
        var displayName: String?
        var username: String?
        var email: String?
        var role: String?
        var quotaMode: String?
        var quotaGB: String?
        var canSharePublic: String?
        /// `invite` or `password`.
        var access: String?
        var password: String?
        var confirm: String?
    }

    struct NewContext: Encodable {
        var title: String
        var section = "admin"
        var user: Web.ShellUser
        var serverName: String
        var canMakeAdmins: Bool
        var linksEnabled: Bool
        var form: Values
        var error: String?
        var errorField: String?

        struct Values: Encodable {
            var displayName = ""
            var username = ""
            var email = ""
            var role = "member"
            var quota: QuotaChoice
            var canSharePublic = true
            var access = "invite"
        }
    }

    func newContext(_ req: Request, form: NewForm? = nil, error: String? = nil, errorField: String? = nil) async throws -> NewContext {
        let (context, me, settings) = try await self.admin(req)
        var values = NewContext.Values(quota: Self.quotaChoice(settings.defaultQuotaBytes, defaultQuota: settings.defaultQuotaBytes))
        if let form {
            values.displayName = form.displayName ?? ""
            values.username = form.username ?? ""
            values.email = form.email ?? ""
            values.role = form.role == "admin" ? "admin" : "member"
            values.quota = QuotaChoice(mode: form.quotaMode ?? "default", gb: form.quotaGB ?? "", defaultLabel: settings.defaultQuotaBytes.map(Web.size))
            values.canSharePublic = form.canSharePublic == "on"
            values.access = form.access == "password" ? "password" : "invite"
        }
        return NewContext(
            title: "Add Person – Attic server",
            user: Web.shellUser(me),
            serverName: settings.name,
            canMakeAdmins: context.user.role == .owner,
            linksEnabled: settings.publicLinksEnabled,
            form: values,
            error: error,
            errorField: errorField,
        )
    }

    @Sendable
    func newPage(req: Request) async throws -> View {
        try await req.view.render("admin-person-new", self.newContext(req))
    }

    @Sendable
    func create(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, settings) = try await self.admin(req)
        let form = try req.content.decode(NewForm.self)
        func fail(_ message: String, field: String?) async throws -> Response {
            try await req.view.render("admin-person-new", self.newContext(req, form: form, error: message, errorField: field))
                .encodeResponse(status: .badRequest, for: req)
        }
        let name = (form.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let username = Accounts.normalizedUsername(form.username ?? "")
        let email = (form.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return try await fail("Enter their name.", field: "displayName") }
        guard Accounts.isValidUsername(username) else {
            return try await fail("Usernames use 2 to 32 lowercase letters, digits, dots, dashes or underscores, and start with a letter or digit.", field: "username")
        }
        if !email.isEmpty, !Self.looksLikeEmail(email) { return try await fail("That email address doesn't look right.", field: "email") }
        let role: UserRole = form.role == "admin" ? .admin : .member
        if role == .admin, context.user.role != .owner { return try await fail("Only the owner can make admins.", field: "role") }
        let quota: Int64?
        do { quota = try Self.quota(mode: form.quotaMode, gb: form.quotaGB, defaultQuota: settings.defaultQuotaBytes) }
        catch let error as FieldError { return try await fail(error.message, field: error.field) }
        let withPassword = form.access == "password"
        if withPassword {
            let password = form.password ?? ""
            guard password.count >= 10 else { return try await fail("Use at least 10 characters for the password.", field: "password") }
            guard password == form.confirm else { return try await fail("The two passwords don't match.", field: "confirm") }
        }

        let created: UserRecord
        let code: String
        do {
            (created, code) = try await req.accounts.createUser(AdminCreateUserRequest(
                username: username, displayName: String(name.prefix(80)), email: email.isEmpty ? nil : email,
                role: role, quotaBytes: quota, canSharePublic: form.canSharePublic == "on",
            ))
        } catch let error as AtticError {
            return try await fail(error.reason, field: error.code == .nameTaken ? "username" : nil)
        }
        await req.accounts.audit(user: context.user, action: "user_created", detail: created.username, ip: req.clientIP)
        if withPassword {
            try await req.accounts.setPassword(of: created, to: form.password ?? "", signOutDevices: false, by: context.user, ip: req.clientIP)
            return req.redirect(to: "/server/people/\(try created.requireID())?created=password")
        }
        return try await self.renderInvite(req, person: created, code: code, isNew: true)
    }

    // MARK: - Invite and sign-in codes

    struct InviteContext: Encodable {
        var title: String
        var section = "admin"
        var user: Web.ShellUser
        var personID: UUID
        var personName: String
        var firstName: String
        var username: String
        var initials: String
        var email: String?
        var isNew: Bool
        var isReset: Bool
        var code: String
        var joinURL: String
        var appURL: String
        var qr: String?
        var expires: String
        var serverName: String
        var mailto: String?
        var message: String
    }

    func renderInvite(_ req: Request, person: UserRecord, code: String, isNew: Bool) async throws -> Response {
        let (_, me, settings) = try await self.admin(req)
        let server = settings.publicBaseURL ?? URL(string: ServerSettings.homeHTTPURL(host: "attic.local", port: req.attic.httpPort))!
        let link = InviteLink(server: server, code: code)
        let isReset = person.passwordHash != nil
        let first = person.displayName.split(separator: " ").first.map(String.init) ?? person.displayName
        let expires = person.inviteExpiresAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "14 days from now"
        let message = isReset
            ? "Hi \(first), here's a link to choose a new password for \(settings.name): \(link.webURL.absoluteString)\n\nIt works once, until \(expires)."
            : "Hi \(first), I've set you up on \(settings.name), our Attic. Open this link to pick a password and get started: \(link.webURL.absoluteString)\n\nIt works once, until \(expires). Your username is \(person.username)."
        let subject = isReset ? "Your new \(settings.name) sign-in link" : "You're invited to \(settings.name)"
        let mailto = person.email.map { email in
            "mailto:\(email)?subject=\(Self.encode(subject))&body=\(Self.encode(message))"
        }
        let view: View = try await req.view.render("admin-invite", InviteContext(
            title: "\(isReset ? "Sign-in link" : "Invite") for \(person.displayName) – Attic server",
            user: Web.shellUser(me),
            personID: try person.requireID(),
            personName: person.displayName,
            firstName: first,
            username: person.username,
            initials: Web.initials(person.displayName),
            email: person.email,
            isNew: isNew,
            isReset: isReset,
            code: code,
            joinURL: link.webURL.absoluteString,
            appURL: link.url.absoluteString,
            qr: QRCode(link.webURL.absoluteString)?.dataURL(),
            expires: expires,
            serverName: settings.name,
            mailto: mailto,
            message: message,
        ))
        // The code exists only on this page; don't let it sit in a cache.
        let response = Web.html(view, status: isNew ? .created : .ok)
        return WebController.uncached(response)
    }

    @Sendable
    func newCode(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, _) = try await self.admin(req)
        let person = try await self.person(req)
        guard Self.permissions(me: context.user, person: person).newCode else { throw Abort(.forbidden) }
        let code = try await req.accounts.resetInvite(person)
        await req.accounts.audit(user: context.user, action: "invite_reset", detail: person.username, ip: req.clientIP)
        return try await self.renderInvite(req, person: person, code: code, isNew: false)
    }

    // MARK: - One person

    struct DeviceRow: Encodable {
        var id: UUID
        var name: String
        var kind: String
        var icon: String
        var lastSeen: String
        var added: String
    }

    struct SignInMethod: Encodable {
        var name: String
        var detail: String
        var on: Bool
    }

    struct ActivityRow: Encodable {
        var when: String
        var what: String
        var detail: String?
    }

    struct PersonContext: Encodable {
        var title: String
        var section = "admin"
        var user: Web.ShellUser
        var person: PersonRow
        var joined: String
        var can: Permissions
        var form: Values
        var linksEnabled: Bool
        var devices: [DeviceRow]
        var methods: [SignInMethod]
        var activity: [ActivityRow]
        var inviteExpires: String?
        var notice: String?
        var error: String?
        var errorField: String?
        var storage: Storage

        struct Values: Encodable {
            var displayName: String
            var email: String
            var role: String
            var quota: QuotaChoice
            var canSharePublic: Bool
        }

        struct Storage: Encodable {
            var used: String
            var limit: String
            var percent: Int?
            var level: String
        }
    }

    struct EditForm: Content {
        var displayName: String?
        var email: String?
        var role: String?
        var quotaMode: String?
        var quotaGB: String?
        var canSharePublic: String?
    }

    static func deviceKind(_ platform: DevicePlatform) -> (String, String) {
        switch platform {
        case .macOS: ("Mac app", "laptop")
        case .iOS: ("iPhone or iPad app", "phone")
        case .web: ("Web browser", "globe")
        case .mcp: ("AI assistant (MCP)", "spark")
        case .other: ("Other", "device")
        }
    }

    static func activityText(_ action: String, isSelf: Bool) -> String {
        switch action {
        case "sign_in": "Signed in"
        case "user_created": "Account created"
        case "user_updated": "Account settings changed"
        case "invite_reset": "New sign-in link made"
        case "invite_redeemed": "Joined with an invite link"
        case "password_set_by_admin": "Password set by an admin"
        case "password_changed": "Changed their password"
        case "identity_linked": "Connected a sign-in account"
        case "identity_unlinked": "Disconnected a sign-in account"
        case "device_revoked": "Signed out a device"
        case "link_created": "Made a share link"
        case "link_revoked": "Revoked a share link"
        case "folder_shared": "Shared a folder"
        case "mcp_authorized": "Connected an AI assistant"
        case "short_domain_chosen": "Picked a short link domain"
        default: action.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    func personContext(_ req: Request, person: UserRecord, form: EditForm? = nil,
                       notice: String? = nil, error: String? = nil, errorField: String? = nil) async throws -> PersonContext {
        let (context, me, settings) = try await self.admin(req)
        let dto = try await req.accounts.userDTO(person)
        let id = try person.requireID()
        let devices = try await DeviceRecord.query(on: req.db)
            .filter(\.$user.$id == id).filter(\.$revokedAt == nil)
            .sort(\.$lastSeenAt, .descending).all()
        let identities = try await IdentityRecord.query(on: req.db).filter(\.$user.$id == id).all()
        let events = try await AuditEventRecord.query(on: req.db)
            .group(.or) { group in
                group.filter(\.$userID == id).filter(\.$detail == person.username).filter(\.$detail =~ (person.username + " ("))
            }
            .sort(\.$at, .descending).limit(12).all()
        let zone = settings.timeZone
        let row = PersonRow(
            id: id, name: dto.displayName, username: dto.username, initials: Web.initials(dto.displayName), email: dto.email,
            role: dto.role.rawValue, roleLabel: Self.roleLabel(dto.role), status: dto.status.rawValue, statusLabel: Self.statusLabel(dto.status),
            usage: dto.quotaBytes.map { "\(Web.size(dto.usedBytes)) of \(Web.size($0))" } ?? Web.size(dto.usedBytes),
            meter: .quota(used: dto.usedBytes, of: dto.quotaBytes, column: 0),
            devices: devices.filter { $0.platform != .web }.count,
            lastActive: dto.lastSeenAt.map { Web.date($0, timeZone: zone) } ?? "Never",
            isMe: id == context.userID,
        )
        let values = form.map {
            PersonContext.Values(
                displayName: $0.displayName ?? "", email: $0.email ?? "", role: $0.role ?? dto.role.rawValue,
                quota: QuotaChoice(mode: $0.quotaMode ?? "default", gb: $0.quotaGB ?? "", defaultLabel: settings.defaultQuotaBytes.map(Web.size)),
                canSharePublic: $0.canSharePublic == "on",
            )
        } ?? PersonContext.Values(
            displayName: dto.displayName, email: dto.email ?? "", role: dto.role.rawValue,
            quota: Self.quotaChoice(dto.quotaBytes, defaultQuota: settings.defaultQuotaBytes), canSharePublic: dto.canSharePublic,
        )
        var methods = [
            SignInMethod(name: "Password", detail: person.passwordHash == nil ? "Not chosen yet" : "Set", on: person.passwordHash != nil),
            SignInMethod(name: "Two-factor", detail: person.totpSecret == nil ? "Off" : "On, with an authenticator app", on: person.totpSecret != nil),
        ]
        for provider in [SignInProvider.apple, .google] {
            let linked = identities.first { $0.provider == provider }
            methods.append(SignInMethod(name: provider == .apple ? "Apple" : "Google",
                                        detail: linked.map { $0.email ?? "Connected" } ?? "Not connected", on: linked != nil))
        }
        let passkeys = try await req.accounts.passkeys(of: dto.id).count
        methods.append(SignInMethod(name: "Passkeys", detail: passkeys == 0 ? "None" : passkeys == 1 ? "1 passkey" : "\(passkeys) passkeys",
                                    on: passkeys > 0))
        let fraction = dto.quotaFraction
        return PersonContext(
            title: "\(dto.displayName) – Attic server",
            user: Web.shellUser(me),
            person: row,
            joined: person.createdAt.map { Web.day($0) } ?? "",
            can: Self.permissions(me: context.user, person: person),
            form: values,
            linksEnabled: settings.publicLinksEnabled,
            devices: devices.map { device in
                let (kind, icon) = Self.deviceKind(device.platform)
                return DeviceRow(id: device.id ?? UUID(), name: device.name, kind: kind, icon: icon,
                                 lastSeen: device.lastSeenAt.map { Web.date($0, timeZone: zone) } ?? "Never",
                                 added: device.createdAt.map { Web.day($0) } ?? "")
            },
            methods: methods,
            activity: events.map { event in
                ActivityRow(when: Web.date(event.at, timeZone: zone),
                            what: event.userID == id ? Self.activityText(event.action, isSelf: true)
                                : "\(Self.activityText(event.action, isSelf: false)) by \(event.username ?? "an admin")",
                            detail: event.client ?? event.ip)
            },
            inviteExpires: person.status == .invited ? person.inviteExpiresAt.map { Web.date($0, timeZone: zone) } : nil,
            notice: notice,
            error: error,
            errorField: errorField,
            storage: PersonContext.Storage(
                used: Web.size(dto.usedBytes),
                limit: dto.quotaBytes.map(Web.size) ?? "No limit",
                percent: fraction.map { min(100, Int(($0 * 100).rounded())) },
                level: dto.quotaLevel.rawValue,
            ),
        )
    }

    @Sendable
    func personPage(req: Request) async throws -> View {
        let person = try await self.person(req)
        let notice: String? = switch req.query[String.self, at: "saved"] ?? req.query[String.self, at: "created"] {
        case "password" where req.query[String.self, at: "created"] != nil: "\(person.displayName) is set up. They can sign in now as \(person.username) with the password you chose."
        case "password": "\(person.displayName)'s password is set. Let them know the new one."
        case "profile": "Changes saved."
        case "on": "\(person.displayName)'s account is on again. They can sign in."
        case "off": "\(person.displayName)'s account is off. Their devices are signed out and their files are kept."
        case "device": "That device is signed out."
        case "devices": "Every device is signed out."
        default: nil
        }
        return try await req.view.render("admin-person", self.personContext(req, person: person, notice: notice))
    }

    @Sendable
    func save(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, settings) = try await self.admin(req)
        let person = try await self.person(req)
        let can = Self.permissions(me: context.user, person: person)
        guard can.edit else { throw Abort(.forbidden) }
        let form = try req.content.decode(EditForm.self)
        func fail(_ message: String, field: String?) async throws -> Response {
            try await req.view.render("admin-person", self.personContext(req, person: person, form: form, error: message, errorField: field))
                .encodeResponse(status: .badRequest, for: req)
        }
        let name = (form.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (form.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return try await fail("Enter their name.", field: "displayName") }
        if !email.isEmpty, !Self.looksLikeEmail(email) { return try await fail("That email address doesn't look right.", field: "email") }
        do {
            person.quotaBytes = try Self.quota(mode: form.quotaMode, gb: form.quotaGB, defaultQuota: settings.defaultQuotaBytes)
        } catch let error as FieldError {
            return try await fail(error.message, field: error.field)
        }
        if can.changeRole, let raw = form.role, let role = UserRole(rawValue: raw), role == .admin || role == .member {
            person.role = role
        }
        person.displayName = String(name.prefix(80))
        person.email = email.isEmpty ? nil : email
        person.canSharePublic = form.canSharePublic == "on"
        try await person.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "user_updated", detail: person.username, ip: req.clientIP)
        return req.redirect(to: "/server/people/\(try person.requireID())?saved=profile")
    }

    struct StatusForm: Content {
        /// `on` or `off`.
        var status: String
    }

    @Sendable
    func setStatus(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, _) = try await self.admin(req)
        let person = try await self.person(req)
        guard Self.permissions(me: context.user, person: person).turnOff else { throw Abort(.forbidden) }
        let form = try req.content.decode(StatusForm.self)
        let id = try person.requireID()
        if form.status == "off" {
            person.status = .disabled
            try await DeviceRecord.query(on: req.db).filter(\.$user.$id == id).filter(\.$revokedAt == nil)
                .set(\.$revokedAt, to: Date()).update()
        } else {
            person.status = person.passwordHash == nil ? .invited : .active
        }
        try await person.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "user_updated", detail: "\(person.username) (turned \(form.status))", ip: req.clientIP)
        return req.redirect(to: "/server/people/\(id)?saved=\(form.status == "off" ? "off" : "on")")
    }

    @Sendable
    func signOutDevice(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, _) = try await self.admin(req)
        let person = try await self.person(req)
        guard Self.permissions(me: context.user, person: person).edit else { throw Abort(.forbidden) }
        let id = try person.requireID()
        guard let deviceID = req.parameters.get("deviceID", as: UUID.self),
              let device = try await DeviceRecord.find(deviceID, on: req.db), device.$user.id == id
        else { throw Abort(.notFound) }
        device.revokedAt = Date()
        try await device.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "device_revoked", detail: "\(person.username) (\(device.name))", ip: req.clientIP)
        return req.redirect(to: "/server/people/\(id)?saved=device#devices")
    }

    @Sendable
    func signOutAllDevices(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, _) = try await self.admin(req)
        let person = try await self.person(req)
        let can = Self.permissions(me: context.user, person: person)
        guard can.edit, !can.isMe else { throw Abort(.forbidden) }
        let id = try person.requireID()
        try await DeviceRecord.query(on: req.db).filter(\.$user.$id == id).filter(\.$revokedAt == nil)
            .set(\.$revokedAt, to: Date()).update()
        await req.accounts.audit(user: context.user, action: "device_revoked", detail: "\(person.username) (every device)", ip: req.clientIP)
        return req.redirect(to: "/server/people/\(id)?saved=devices#devices")
    }

    // MARK: - Deleting

    struct DeleteContext: Encodable {
        var title: String
        var section = "admin"
        var user: Web.ShellUser
        var person: PersonRow
        var files: String
        var sharedFolders: Int
        var links: Int
        var trashDays: Int
        var error: String?
    }

    func deleteContext(_ req: Request, person: UserRecord, error: String? = nil) async throws -> DeleteContext {
        let (_, me, _) = try await self.admin(req)
        let id = try person.requireID()
        let dto = try await req.accounts.userDTO(person)
        let shared = try await SpaceRecord.query(on: req.db).filter(\.$owner.$id == id).all().filter { $0.kind == .shared }.count
        let links = try await ShareLinkRecord.query(on: req.db).filter(\.$revokedAt == nil).all()
            .filter { $0.isActive() && $0.createdBy == id }.count
        return DeleteContext(
            title: "Delete \(person.displayName) – Attic server",
            user: Web.shellUser(me),
            person: PersonRow(id: id, name: dto.displayName, username: dto.username, initials: Web.initials(dto.displayName), email: dto.email,
                              role: dto.role.rawValue, roleLabel: Self.roleLabel(dto.role), status: dto.status.rawValue,
                              statusLabel: Self.statusLabel(dto.status), usage: Web.size(dto.usedBytes), meter: nil, devices: 0,
                              lastActive: "", isMe: false),
            files: Web.size(dto.usedBytes),
            sharedFolders: shared,
            links: links,
            trashDays: 30,
            error: error,
        )
    }

    @Sendable
    func deletePage(req: Request) async throws -> View {
        let (context, _, _) = try await self.admin(req)
        let person = try await self.person(req)
        guard Self.permissions(me: context.user, person: person).delete else { throw Abort(.forbidden) }
        return try await req.view.render("admin-person-delete", self.deleteContext(req, person: person))
    }

    struct DeleteForm: Content {
        var confirmUsername: String?
    }

    @Sendable
    func delete(req: Request) async throws -> Response {
        try Self.sameSite(req)
        let (context, _, _) = try await self.admin(req)
        let person = try await self.person(req)
        guard Self.permissions(me: context.user, person: person).delete else { throw Abort(.forbidden) }
        let form = try req.content.decode(DeleteForm.self)
        guard Accounts.normalizedUsername(form.confirmUsername ?? "") == person.username else {
            return try await req.view.render("admin-person-delete",
                                             self.deleteContext(req, person: person, error: "Type \(person.username) to confirm."))
                .encodeResponse(status: .badRequest, for: req)
        }
        let name = person.displayName
        try await req.store.deleteUser(person)
        await req.accounts.audit(user: context.user, action: "user_deleted", detail: person.username, ip: req.clientIP)
        return req.redirect(to: "/server?deleted=\(Self.encode(name))")
    }
}
