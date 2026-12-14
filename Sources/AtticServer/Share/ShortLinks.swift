import Fluent
import Foundation
import SQLKit
import Vapor

/// Short domains: `https://<short host>/<code>` sends people on to the link's page on the
/// main address, like a bit.ly link. A short domain answers nothing else, so it never shows
/// sign-in, the admin console or anyone's files directly. There can be several; each
/// account picks one, or turns short links off.
enum ShortLinks {
    static let codeLength = 6
    /// An account's choice that turns short links off.
    static let off = "off"
    /// `/`, `/<code>`, or `/<token>` for short links handed out before codes.
    static let pathPattern = "^/([A-Za-z0-9]{6,64})?$"

    static func code(inPath path: String) -> String? {
        let code = path.dropFirst()
        guard path.hasPrefix("/"), (Self.codeLength...64).contains(code.count),
              code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return String(code)
    }

    /// A code no other link has.
    static func uniqueCode(on db: any Database) async throws -> String {
        for _ in 0..<20 {
            let code = RandomToken.shortCode()
            if try await ShareLinkRecord.query(on: db).filter(\.$shortCode == code).count() == 0 { return code }
        }
        throw AtticError(.internalError, "Couldn't find a free short code.")
    }

    /// Gives every link without a code one: all links, when the server updates to codes.
    static func assignMissingCodes(on db: any Database) async throws {
        // Only the ID is read: this runs in a migration, before later columns exist.
        let ids = try await ShareLinkRecord.query(on: db).filter(\.$shortCode == nil).field(\.$id).all().compactMap(\.id)
        for id in ids {
            try await ShareLinkRecord.query(on: db).filter(\.$id == id)
                .set(\.$shortCode, to: self.uniqueCode(on: db)).update()
        }
    }

    /// `atc.li`, from whatever the admin typed: `https://ATC.li/`, `atc.li.`, and so on.
    static func normalizedHost(_ text: String) -> String? {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: host), let parsed = url.host(), url.scheme != nil { host = parsed }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "/."))
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.count <= 253,
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-")
                  && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } })
        else { return nil }
        return host
    }
}

/// Adds each person's short domain choice and a short code to every link, old ones included.
struct AddShortCodes: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.schema(UserRecord.schema).field("short_link_domain", .string).update()
        try await database.schema(ShareLinkRecord.schema).field("short_code", .string).update()
        if let sql = database as? any SQLDatabase {
            try await sql.raw("CREATE UNIQUE INDEX share_links_short_code ON share_links (short_code)").run()
        }
        try await ShortLinks.assignMissingCodes(on: database)
    }

    func revert(on database: any Database) async throws {
        if let sql = database as? any SQLDatabase {
            try await sql.raw("DROP INDEX IF EXISTS share_links_short_code").run()
        }
        try await database.schema(ShareLinkRecord.schema).deleteField("short_code").update()
        try await database.schema(UserRecord.schema).deleteField("short_link_domain").update()
    }
}

/// Answers requests for the short domains before anything else sees them.
struct ShortLinkMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard let hostHeader = request.headers.first(name: .host) else { return try await next.respond(to: request) }
        let host = hostHeader.split(separator: ":").first.map { $0.lowercased() } ?? ""
        let settings = try await request.settings.current()
        guard settings.shortLinkDomains.contains(where: { $0.host == host }) else { return try await next.respond(to: request) }
        guard request.method == .GET || request.method == .HEAD, let base = settings.remoteBaseURL else {
            return Response(status: .notFound)
        }
        if request.url.path == "/" { return request.redirect(to: base.absoluteString) }
        guard let code = ShortLinks.code(inPath: request.url.path) else { return Response(status: .notFound) }

        let limiter = request.application.shortLinkLimiter
        let ip = request.clientIP
        if await limiter.isLocked(ip) { return Response(status: .tooManyRequests) }
        let token: String
        if let link = try await ShareLinkRecord.query(on: request.db).filter(\.$shortCode == code).first() {
            token = link.token
        } else if code.count > ShortLinks.codeLength {
            // A short link from before codes carried the whole token.
            token = code
        } else {
            await limiter.recordFailure(ip)
            return Response(status: .notFound)
        }
        // Not permanent: the link can be revoked or the main address can change.
        let response = request.redirect(to: base.appending(path: "files/\(token)").absoluteString, redirectType: .normal)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }
}

extension Application {
    private struct ShortLinkLimiterKey: StorageKey {
        typealias Value = RateLimiter
    }

    /// 30 short codes that match no link, per IP, in 15 minutes.
    var shortLinkLimiter: RateLimiter {
        if let limiter = self.storage[ShortLinkLimiterKey.self] { return limiter }
        let limiter = RateLimiter(limit: 30, window: 15 * 60)
        self.storage[ShortLinkLimiterKey.self] = limiter
        return limiter
    }
}

extension ShortLinks {
    /// Checks a new short domain. With remote access through Cloudflare, also adds the DNS
    /// record and the tunnel route, using the token saved at setup, and undoes them if a step fails.
    static func connect(host: String, app: Application, client: any Client) async throws -> ServerSettings.ShortLinkSettings {
        let settings = try await app.settings.current()
        let existing = settings.shortLinkDomains.map(\.host)
        if existing.contains(host) {
            throw AtticError(.badRequest, "\(host) is already a short domain.")
        }
        guard settings.remoteBaseURL != nil else {
            throw AtticError(.badRequest, "Set up remote access first: short links send people on to Attic's public address.")
        }
        if host == settings.remoteBaseURL?.host() {
            throw AtticError(.badRequest, "Use a different domain from Attic's own address.")
        }
        guard let cloudflare = settings.cloudflare else { return .init(host: host) }
        let api = try CloudflareAPI(token: app.identity.open(cloudflare.sealedToken), client: client)
        let zone: CloudflareAPI.Zone
        do {
            zone = try await api.zone(for: host)
        } catch {
            throw AtticError(.badRequest, "Cloudflare: \(error). Add \(host) to the same Cloudflare account, and give the token DNS · Edit on it.")
        }
        let origin = "http://127.0.0.1:\(app.attic.httpPort)"
        try await api.configureTunnel(account: cloudflare.accountID, tunnel: cloudflare.tunnelID,
                                      ingress: CloudflareAPI.ingress(hostname: cloudflare.hostname, origin: origin, shortHosts: existing + [host]))
        do {
            let record = try await api.createCNAME(zone: zone.id, name: host, tunnel: cloudflare.tunnelID)
            return .init(host: host, zoneID: zone.id, dnsRecordID: record.id)
        } catch {
            try? await api.configureTunnel(account: cloudflare.accountID, tunnel: cloudflare.tunnelID,
                                           ingress: CloudflareAPI.ingress(hostname: cloudflare.hostname, origin: origin, shortHosts: existing))
            throw AtticError(.badRequest, "Cloudflare couldn't add the DNS record for \(host): \(error). If \(host) already points somewhere, remove that record first.")
        }
    }

    /// Removes what `connect` added in Cloudflare, keeping the routes of the domains that
    /// stay. Best effort: the setting goes either way.
    static func disconnect(_ short: ServerSettings.ShortLinkSettings, app: Application, client: any Client) async {
        guard let settings = try? await app.settings.current(), let cloudflare = settings.cloudflare,
              let token = try? app.identity.open(cloudflare.sealedToken) else { return }
        let api = CloudflareAPI(token: token, client: client)
        if let zone = short.zoneID, let record = short.dnsRecordID {
            try? await api.deleteRecord(zone: zone, record: record)
        }
        try? await api.configureTunnel(account: cloudflare.accountID, tunnel: cloudflare.tunnelID,
                                       ingress: CloudflareAPI.ingress(hostname: cloudflare.hostname, origin: "http://127.0.0.1:\(app.attic.httpPort)",
                                                                     shortHosts: settings.shortLinkDomains.map(\.host).filter { $0 != short.host }))
    }
}
