import AtticAPI
import Fluent
import Vapor

/// Server › People: the list, adding someone (with an invite or a password), one person's
/// details, their invite or sign-in code, turning them off, their devices and deleting them.
extension AdminWebAPIController {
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
            newCode: person.role != .owner && (isMe || iAmOwner || !person.role.isAdmin),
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

    static func quotaChoice(_ quota: Int64?, defaultQuota: Int64?) -> QuotaChoice {
        let label = defaultQuota.map { Web.size($0) }
        guard let quota else { return QuotaChoice(mode: "none", gb: defaultQuota.map(gbString) ?? "50", defaultLabel: label) }
        if quota == defaultQuota { return QuotaChoice(mode: "default", gb: gbString(quota), defaultLabel: label) }
        return QuotaChoice(mode: "custom", gb: gbString(quota), defaultLabel: label)
    }

    /// Reads the storage choice. Throws for a number that isn't one.
    static func quota(mode: String?, gb: String?, defaultQuota: Int64?) throws -> Int64? {
        switch mode ?? "default" {
        case "none": return nil
        case "custom":
            let text = (gb ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            guard let value = Double(text), value > 0, value < 1_000_000 else {
                throw AtticError(.badRequest, "Enter a storage limit in GB, like 50 or 0.5.")
            }
            return Int64((value * 1e9).rounded())
        default: return defaultQuota
        }
    }

    static func person(_ req: Request) async throws -> UserRecord {
        guard let id = req.parameters.get("userID", as: UUID.self), let person = try await UserRecord.find(id, on: req.db) else {
            throw AtticError.notFound("Person")
        }
        return person
    }

    static func roleLabel(_ role: UserRole) -> String { role.rawValue.capitalized }

    static func statusLabel(_ status: UserStatus) -> String? {
        switch status {
        case .active: nil
        case .invited: "Invited"
        case .disabled: "Turned off"
        }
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
        var meter: Meter?
        var devices: Int
        var lastActive: String
        var isMe: Bool
    }

    struct PeoplePage: Encodable {
        var stats: [Stat]
        var notice: String?
        var people: [PersonRow]
        var counts: [String: Int]
        /// What Add Person needs.
        var serverName: String
        var canMakeAdmins: Bool
        var linksEnabled: Bool
        var defaultQuota: QuotaChoice
    }

    @Sendable
    func people(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let users = try await UserRecord.query(on: req.db).all()
            .sorted { ($0.role > $1.role) || ($0.role == $1.role && $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending) }
        let devices = try await DeviceRecord.query(on: req.db).filter(\.$revokedAt == nil).all()
        let links = try await ShareLinkRecord.query(on: req.db).filter(\.$revokedAt == nil).all().filter { $0.isActive() }
        let report = try await req.store.storageReport()

        var notice: String?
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
                meter: .quota(used: dto.usedBytes, of: dto.quotaBytes),
                devices: devices.filter { $0.$user.id == id && $0.platform != .web }.count,
                lastActive: dto.lastSeenAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Never",
                isMe: id == context.userID,
            ))
        }
        let total = max(report.volumeTotalBytes, 1)
        let invited = users.filter { $0.status == .invited }.count
        let disabled = users.filter { $0.status == .disabled }.count
        let syncing = devices.filter { $0.platform == .macOS || $0.platform == .iOS }.count
        return try Self.json(PeoplePage(
            stats: [
                Stat(label: "People", value: "\(users.count)", detail: "\(invited) invited · \(disabled) turned off"),
                Stat(label: "Storage used", value: String(format: "%.1f%%", Double(report.atticUsedBytes) / Double(total) * 100),
                     detail: "\(Web.size(report.atticUsedBytes)) of \(Web.size(report.volumeTotalBytes))"),
                Stat(label: "Devices syncing", value: "\(syncing)", detail: "Macs, iPhones and iPads"),
                Stat(label: "Active share links", value: "\(links.count)", detail: "Across everyone"),
            ],
            notice: notice,
            people: rows,
            counts: [
                "all": rows.count,
                "admins": rows.filter { $0.role == "admin" || $0.role == "owner" }.count,
                "invited": invited,
                "disabled": disabled,
            ],
            serverName: settings.name,
            canMakeAdmins: context.user.role == .owner,
            linksEnabled: settings.publicLinksEnabled,
            defaultQuota: Self.quotaChoice(settings.defaultQuotaBytes, defaultQuota: settings.defaultQuotaBytes),
        ))
    }

    // MARK: - Adding someone

    struct NewPersonBody: Content {
        var displayName: String?
        var username: String?
        var email: String?
        var role: String?
        var quotaMode: String?
        var quotaGB: String?
        var canSharePublic: Bool?
        /// `invite` or `password`.
        var access: String?
        var password: String?
        var confirm: String?
    }

    struct Created: Encodable {
        var id: UUID
        /// Only for an invite: the code exists nowhere else.
        var invite: Invite?
    }

    @Sendable
    func createPerson(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let body = try req.content.decode(NewPersonBody.self)
        let name = (body.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let username = Accounts.normalizedUsername(body.username ?? "")
        let email = (body.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { throw AtticError(.badRequest, "Enter their name.") }
        guard Accounts.isValidUsername(username) else {
            throw AtticError(.badRequest, "Usernames use 2 to 32 lowercase letters, digits, dots, dashes or underscores, and start with a letter or digit.")
        }
        if !email.isEmpty, !AdminPeopleController.looksLikeEmail(email) { throw AtticError(.badRequest, "That email address doesn't look right.") }
        let role: UserRole = body.role == "admin" ? .admin : .member
        if role == .admin, context.user.role != .owner { throw AtticError(.forbidden, "Only the owner can make admins.") }
        let quota = try Self.quota(mode: body.quotaMode, gb: body.quotaGB, defaultQuota: settings.defaultQuotaBytes)
        let withPassword = body.access == "password"
        if withPassword {
            let password = body.password ?? ""
            guard password.count >= 10 else { throw AtticError(.badRequest, "Use at least 10 characters for the password.") }
            guard password == body.confirm else { throw AtticError(.badRequest, "The two passwords don't match.") }
        }

        let (created, code) = try await req.accounts.createUser(AdminCreateUserRequest(
            username: username, displayName: String(name.prefix(80)), email: email.isEmpty ? nil : email,
            role: role, quotaBytes: quota, canSharePublic: body.canSharePublic ?? true,
        ))
        await req.accounts.audit(user: context.user, action: "user_created", detail: created.username, ip: req.clientIP)
        if withPassword {
            try await req.accounts.setPassword(of: created, to: body.password ?? "", signOutDevices: false, by: context.user, ip: req.clientIP)
            return try Self.json(Created(id: created.requireID()), status: .created)
        }
        let invite = try await Self.invite(req, person: created, code: code, settings: settings, isNew: true)
        return try Self.json(Created(id: created.requireID(), invite: invite), status: .created)
    }

    // MARK: - Invite and sign-in codes

    /// An invite or sign-in link, shown once in a sheet.
    struct Invite: Encodable {
        var personID: UUID
        var personName: String
        var firstName: String
        var username: String
        var initials: String
        var email: String?
        var isNew: Bool
        /// They have a password already: the link chooses a new one.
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

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    static func invite(_ req: Request, person: UserRecord, code: String, settings: ServerSettings, isNew: Bool) async throws -> Invite {
        let server = settings.publicBaseURL ?? URL(string: ServerSettings.homeHTTPURL(host: "attic.local", port: req.attic.httpPort))!
        let link = InviteLink(server: server, code: code)
        let isReset = person.passwordHash != nil
        let first = person.displayName.split(separator: " ").first.map(String.init) ?? person.displayName
        let expires = person.inviteExpiresAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "14 days from now"
        let message = isReset
            ? "Hi \(first), here's a link to choose a new password for \(settings.name): \(link.webURL.absoluteString)\n\nIt works once, until \(expires)."
            : "Hi \(first), I've set you up on \(settings.name), our Attic. Open this link to pick a password and get started: \(link.webURL.absoluteString)\n\nIt works once, until \(expires). Your username is \(person.username)."
        let subject = isReset ? "Your new \(settings.name) sign-in link" : "You're invited to \(settings.name)"
        return try Invite(
            personID: person.requireID(),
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
            mailto: person.email.map { "mailto:\($0)?subject=\(Self.encode(subject))&body=\(Self.encode(message))" },
            message: message,
        )
    }

    /// A new invite, or a sign-in link for someone who has a password. Earlier codes stop working.
    @Sendable
    func newCode(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        guard Self.permissions(me: context.user, person: person).newCode else { throw AtticError.forbidden }
        let code = try await req.accounts.resetInvite(person)
        await req.accounts.audit(user: context.user, action: "invite_reset", detail: person.username, ip: req.clientIP)
        return try await Self.json(Self.invite(req, person: person, code: code, settings: settings, isNew: false))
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

    struct PersonPage: Encodable {
        var person: PersonRow
        var joined: String
        var can: Permissions
        var form: Values
        var linksEnabled: Bool
        var devices: [DeviceRow]
        var methods: [SignInMethod]
        var activity: [ActivityRow]
        var inviteExpires: String?
        var storage: Storage
        /// What deleting them takes with it; only when they can be deleted.
        var deletion: Deletion?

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

        struct Deletion: Encodable {
            var files: String
            var sharedFolders: Int
            var links: Int
            var trashDays: Int
        }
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

    static func activityText(_ action: String) -> String {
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

    static func personPage(_ req: Request, person: UserRecord, context: AuthContext, settings: ServerSettings) async throws -> PersonPage {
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
            meter: .quota(used: dto.usedBytes, of: dto.quotaBytes),
            devices: devices.filter { $0.platform != .web }.count,
            lastActive: dto.lastSeenAt.map { Web.date($0, timeZone: zone) } ?? "Never",
            isMe: id == context.userID,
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
        let can = Self.permissions(me: context.user, person: person)
        var deletion: PersonPage.Deletion?
        if can.delete {
            let shared = try await SpaceRecord.query(on: req.db).filter(\.$owner.$id == id).all().filter { $0.kind == .shared }.count
            let links = try await ShareLinkRecord.query(on: req.db).filter(\.$revokedAt == nil).all()
                .filter { $0.isActive() && $0.createdBy == id }.count
            deletion = .init(files: Web.size(dto.usedBytes), sharedFolders: shared, links: links, trashDays: 30)
        }
        let fraction = dto.quotaFraction
        return PersonPage(
            person: row,
            joined: person.createdAt.map { Web.day($0) } ?? "",
            can: can,
            form: .init(displayName: dto.displayName, email: dto.email ?? "", role: dto.role.rawValue,
                        quota: Self.quotaChoice(dto.quotaBytes, defaultQuota: settings.defaultQuotaBytes), canSharePublic: dto.canSharePublic),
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
                            what: event.userID == id ? Self.activityText(event.action)
                                : "\(Self.activityText(event.action)) by \(event.username ?? "an admin")",
                            detail: event.client ?? event.ip)
            },
            inviteExpires: person.status == .invited ? person.inviteExpiresAt.map { Web.date($0, timeZone: zone) } : nil,
            storage: .init(
                used: Web.size(dto.usedBytes),
                limit: dto.quotaBytes.map(Web.size) ?? "No limit",
                percent: fraction.map { min(100, Int(($0 * 100).rounded())) },
                level: dto.quotaLevel.rawValue,
            ),
            deletion: deletion,
        )
    }

    @Sendable
    func person(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        return try await Self.json(Self.personPage(req, person: person, context: context, settings: settings))
    }

    struct EditBody: Content {
        var displayName: String?
        var email: String?
        var role: String?
        var quotaMode: String?
        var quotaGB: String?
        var canSharePublic: Bool?
    }

    /// Saves the profile, role, storage limit and sharing; answers with the page as it is now.
    @Sendable
    func savePerson(req: Request) async throws -> Response {
        let (context, settings) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        let can = Self.permissions(me: context.user, person: person)
        guard can.edit else { throw AtticError(.forbidden, "Only the owner can change the owner's account.") }
        let body = try req.content.decode(EditBody.self)
        let name = (body.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (body.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { throw AtticError(.badRequest, "Enter their name.") }
        if !email.isEmpty, !AdminPeopleController.looksLikeEmail(email) { throw AtticError(.badRequest, "That email address doesn't look right.") }
        person.quotaBytes = try Self.quota(mode: body.quotaMode, gb: body.quotaGB, defaultQuota: settings.defaultQuotaBytes)
        if can.changeRole, let raw = body.role, let role = UserRole(rawValue: raw), role == .admin || role == .member {
            person.role = role
        }
        person.displayName = String(name.prefix(80))
        person.email = email.isEmpty ? nil : email
        person.canSharePublic = body.canSharePublic ?? false
        try await person.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "user_updated", detail: person.username, ip: req.clientIP)
        return try await Self.json(Self.personPage(req, person: person, context: context, settings: settings))
    }

    struct StatusBody: Content {
        /// `on` or `off`.
        var status: String
    }

    @Sendable
    func setStatus(req: Request) async throws -> HTTPStatus {
        let (context, _) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        guard Self.permissions(me: context.user, person: person).turnOff else { throw AtticError.forbidden }
        let body = try req.content.decode(StatusBody.self)
        guard body.status == "on" || body.status == "off" else { throw AtticError(.badRequest, "Turn the account on or off.") }
        let id = try person.requireID()
        if body.status == "off" {
            person.status = .disabled
            try await DeviceRecord.query(on: req.db).filter(\.$user.$id == id).filter(\.$revokedAt == nil)
                .set(\.$revokedAt, to: Date()).update()
        } else {
            person.status = person.passwordHash == nil ? .invited : .active
        }
        try await person.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "user_updated", detail: "\(person.username) (turned \(body.status))", ip: req.clientIP)
        return .noContent
    }

    struct PasswordBody: Content {
        var password: String
        var confirm: String
        var signOutDevices: Bool?
    }

    /// Sets someone's password (there's no email reset). `Accounts.setPassword` says who may.
    @Sendable
    func setPassword(req: Request) async throws -> HTTPStatus {
        let (context, _) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        let body = try req.content.decode(PasswordBody.self)
        guard body.password == body.confirm else { throw AtticError(.badRequest, "The two passwords don't match.") }
        try await req.accounts.setPassword(of: person, to: body.password, signOutDevices: body.signOutDevices ?? true,
                                           by: context.user, ip: req.clientIP)
        return .noContent
    }

    @Sendable
    func signOutDevice(req: Request) async throws -> HTTPStatus {
        let (context, _) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        guard Self.permissions(me: context.user, person: person).edit else { throw AtticError.forbidden }
        let id = try person.requireID()
        guard let deviceID = req.parameters.get("deviceID", as: UUID.self),
              let device = try await DeviceRecord.find(deviceID, on: req.db), device.$user.id == id
        else { throw AtticError.notFound("Device") }
        device.revokedAt = Date()
        try await device.update(on: req.db)
        await req.accounts.audit(user: context.user, action: "device_revoked", detail: "\(person.username) (\(device.name))", ip: req.clientIP)
        return .noContent
    }

    @Sendable
    func signOutAllDevices(req: Request) async throws -> HTTPStatus {
        let (context, _) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        let can = Self.permissions(me: context.user, person: person)
        guard can.edit, !can.isMe else { throw AtticError.forbidden }
        let id = try person.requireID()
        try await DeviceRecord.query(on: req.db).filter(\.$user.$id == id).filter(\.$revokedAt == nil)
            .set(\.$revokedAt, to: Date()).update()
        await req.accounts.audit(user: context.user, action: "device_revoked", detail: "\(person.username) (every device)", ip: req.clientIP)
        return .noContent
    }

    // MARK: - Deleting

    struct DeleteBody: Content {
        var confirmUsername: String?
    }

    /// Deletes someone once their username is typed: files go to the admin trash for 30 days.
    @Sendable
    func deletePerson(req: Request) async throws -> HTTPStatus {
        let (context, _) = try await Self.requireAdmin(req)
        let person = try await Self.person(req)
        guard Self.permissions(me: context.user, person: person).delete else { throw AtticError.forbidden }
        let body = try req.content.decode(DeleteBody.self)
        guard Accounts.normalizedUsername(body.confirmUsername ?? "") == person.username else {
            throw AtticError(.badRequest, "Type \(person.username) to confirm.")
        }
        try await req.store.deleteUser(person)
        await req.accounts.audit(user: context.user, action: "user_deleted", detail: person.username, ip: req.clientIP)
        return .noContent
    }
}
