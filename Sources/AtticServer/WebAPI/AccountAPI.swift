import AtticAPI
import Fluent
import Vapor

/// The Account page: sign-in methods, passkeys, how long new links last and which short-link
/// address they use. Changes go through the apps' endpoints where they exist
/// (`PUT /me/link-preferences`, `DELETE /me/identities/:id`), passkeys through
/// `PasskeyWebController`, and the short-link choice here.
struct AccountAPI {
    func boot(_ web: any RoutesBuilder) {
        web.get("account", use: self.account)
        web.put("account", "short-link", use: self.saveShortLinkChoice)
    }

    struct Identity: Encodable {
        var id: UUID
        /// Google or Apple.
        var provider: String
        var email: String
        var connected: String
        var lastUsed: String
    }

    struct Passkey: Encodable {
        var id: UUID
        var name: String
        var address: String
        var added: String
        var lastUsed: String
    }

    struct ShortLinkOption: Encodable {
        var value: String
        var title: String
        var example: String
        var selected: Bool
    }

    struct LinkExpiryOption: Encodable {
        var value: Int
        var title: String
        var selected: Bool
        /// Longer than the admin allows.
        var disabled: Bool
    }

    struct Account: Encodable {
        var identities: [Identity]
        var canConnectApple: Bool
        var canConnectGoogle: Bool
        /// Neither Google nor Apple is set up for the web on this server.
        var setUpHint: Bool
        var passkeys: [Passkey]
        /// False on an address browsers won't use passkeys on, such as http or an IP address.
        var passkeysAvailable: Bool
        /// Empty without short domains or remote access.
        var shortLinks: [ShortLinkOption]
        var linkExpiry: [LinkExpiryOption]
        /// The longest the admin allows, in days; 0 for no limit.
        var linkExpiryLimit: Int
    }

    /// 30, 60 or 90 days, or never: the same choice as Settings › Account in the apps.
    static func linkExpiryOptions(_ preferences: LinkPreferencesDTO) -> [LinkExpiryOption] {
        LinkPreferencesDTO.choices.map { days in
            LinkExpiryOption(
                value: days,
                title: days == 0 ? "Never" : "After \(days) days",
                selected: days == preferences.publicLinkExpiryDays,
                disabled: !preferences.allows(days),
            )
        }
    }

    /// One choice per short domain, then Off. Empty without short domains or remote access.
    static func shortLinkOptions(settings: ServerSettings, choice: String?) -> [ShortLinkOption] {
        guard let remote = settings.remoteBaseURL, !settings.shortLinkDomains.isEmpty else { return [] }
        let current = settings.shortLinkBaseURL(choice: choice)?.host()
        var options = settings.shortLinkDomains.enumerated().map { index, domain in
            ShortLinkOption(
                value: domain.host,
                title: index == 0 ? "\(domain.host) (the server's default)" : domain.host,
                example: "https://\(domain.host)/abc123",
                selected: current == domain.host,
            )
        }
        options.append(ShortLinkOption(
            value: ShortLinks.off,
            title: "Off",
            example: remote.appending(path: "files/…").absoluteString.removingPercentEncoding ?? "",
            selected: current == nil,
        ))
        return options
    }

    @Sendable
    func account(req: Request) async throws -> Response {
        let context = try req.requireAuth(.full)
        let settings = try await req.settings.current()
        let availability = settings.signInAvailability
        let identities = try await req.accounts.identities(of: context.userID)
        let passkeys = try await req.accounts.passkeys(of: context.userID).map { passkey in
            Passkey(
                id: try passkey.requireID(),
                name: passkey.name,
                address: passkey.relyingPartyID,
                added: passkey.createdAt.map(Web.day) ?? "",
                lastUsed: passkey.lastUsedAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Not yet",
            )
        }
        return try WebAPI.json(Account(
            identities: identities.map { identity in
                Identity(
                    id: identity.id,
                    provider: SignInWebController.name(identity.provider),
                    email: identity.email ?? "",
                    connected: Web.day(identity.createdAt),
                    lastUsed: identity.lastUsedAt.map { Web.date($0, timeZone: settings.timeZone) } ?? "Not yet",
                )
            },
            canConnectApple: availability.appleOnWeb && !identities.contains { $0.provider == .apple },
            canConnectGoogle: availability.google && !identities.contains { $0.provider == .google },
            setUpHint: !availability.appleOnWeb && !availability.google,
            passkeys: passkeys,
            passkeysAvailable: PasskeyRelyingParty(req) != nil,
            shortLinks: Self.shortLinkOptions(settings: settings, choice: context.user.shortLinkDomain),
            linkExpiry: Self.linkExpiryOptions(LinkPreferences.dto(for: context.user, settings: settings)),
            linkExpiryLimit: settings.maxLinkExpiryDays,
        ))
    }

    struct ShortLinkChoice: Content {
        var choice: String
    }

    /// The address this person's share links use when copied: one of the short domains, or
    /// `off` for the full remote address. Their existing links change with it.
    @Sendable
    func saveShortLinkChoice(req: Request) async throws -> HTTPStatus {
        let context = try req.requireAuth(.full)
        let body = try req.content.decode(ShortLinkChoice.self)
        let settings = try await req.settings.current()
        guard body.choice == ShortLinks.off || settings.shortLinkDomains.contains(where: { $0.host == body.choice }) else {
            throw AtticError(.badRequest, "That isn't one of this server's short-link addresses.")
        }
        guard let user = try await UserRecord.find(context.userID, on: req.db) else { throw AtticError.notFound("Account") }
        user.shortLinkDomain = body.choice
        try await user.update(on: req.db)
        await req.accounts.audit(user: user, action: "short_domain_chosen", detail: body.choice, ip: req.clientIP)
        return .noContent
    }
}
