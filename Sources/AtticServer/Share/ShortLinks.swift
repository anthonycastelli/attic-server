import Foundation
import Vapor

/// The short link domain: `https://<short host>/<token>` sends people on to the link's
/// page on the main address. That domain answers nothing else, so it never shows sign-in,
/// the admin console or anyone's files directly.
enum ShortLinks {
    /// `/` or `/<token>`; tokens are letters and digits.
    static let pathPattern = "^/([A-Za-z0-9]{8,64})?$"

    static func token(inPath path: String) -> String? {
        let token = path.dropFirst()
        guard path.hasPrefix("/"), (8...64).contains(token.count), token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return String(token)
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

/// Answers requests for the short link domain before anything else sees them.
struct ShortLinkMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard let hostHeader = request.headers.first(name: .host) else { return try await next.respond(to: request) }
        let host = hostHeader.split(separator: ":").first.map { $0.lowercased() } ?? ""
        let settings = try await request.settings.current()
        guard let short = settings.shortLinks, host == short.host else { return try await next.respond(to: request) }
        guard request.method == .GET || request.method == .HEAD, let base = settings.remoteBaseURL else {
            return Response(status: .notFound)
        }
        if request.url.path == "/" { return request.redirect(to: base.absoluteString) }
        guard let token = ShortLinks.token(inPath: request.url.path) else { return Response(status: .notFound) }
        // Not permanent: the link can be revoked or the main address can change.
        let response = request.redirect(to: base.appending(path: "files/\(token)").absoluteString, redirectType: .normal)
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        return response
    }
}

extension ShortLinks {
    /// Saves the short domain. With remote access through Cloudflare, also adds the DNS record
    /// and the tunnel route, using the token saved at setup, and undoes them if a step fails.
    static func connect(host: String, app: Application, client: any Client) async throws -> ServerSettings.ShortLinkSettings {
        let settings = try await app.settings.current()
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
                                      ingress: CloudflareAPI.ingress(hostname: cloudflare.hostname, origin: origin, shortHost: host))
        do {
            let record = try await api.createCNAME(zone: zone.id, name: host, tunnel: cloudflare.tunnelID)
            return .init(host: host, zoneID: zone.id, dnsRecordID: record.id)
        } catch {
            try? await api.configureTunnel(account: cloudflare.accountID, tunnel: cloudflare.tunnelID,
                                           ingress: CloudflareAPI.ingress(hostname: cloudflare.hostname, origin: origin))
            throw AtticError(.badRequest, "Cloudflare couldn't add the DNS record for \(host): \(error). If \(host) already points somewhere, remove that record first.")
        }
    }

    /// Removes what `connect` added in Cloudflare. Best effort: the setting goes either way.
    static func disconnect(_ short: ServerSettings.ShortLinkSettings, app: Application, client: any Client) async {
        guard let settings = try? await app.settings.current(), let cloudflare = settings.cloudflare,
              let token = try? app.identity.open(cloudflare.sealedToken) else { return }
        let api = CloudflareAPI(token: token, client: client)
        if let zone = short.zoneID, let record = short.dnsRecordID {
            try? await api.deleteRecord(zone: zone, record: record)
        }
        try? await api.configureTunnel(account: cloudflare.accountID, tunnel: cloudflare.tunnelID,
                                       ingress: CloudflareAPI.ingress(hostname: cloudflare.hostname, origin: "http://127.0.0.1:\(app.attic.httpPort)"))
    }
}
