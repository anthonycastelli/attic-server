import Foundation
import Vapor

/// The few Cloudflare API calls remote access needs: check the token, find the zone,
/// create a tunnel with its routes, and point one DNS name at it.
struct CloudflareAPI: Sendable {
    var token: String
    var client: any Client
    var baseURL = "https://api.cloudflare.com/client/v4"

    struct Envelope<Result: Decodable>: Decodable {
        var success: Bool
        var errors: [Message]
        var result: Result?
    }

    struct Message: Decodable {
        var code: Int
        var message: String
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    struct Zone: Decodable {
        var id: String
        var name: String
        var account: Account

        struct Account: Decodable {
            var id: String
        }
    }

    struct Tunnel: Decodable {
        var id: String
        var name: String
    }

    struct DNSRecord: Decodable {
        var id: String
    }

    struct TokenStatus: Decodable {
        var status: String
    }

    struct Empty: Decodable {}

    private func call<Result: Decodable>(
        _ method: HTTPMethod, _ path: String, query: String = "", body: (any Encodable & Sendable)? = nil, as _: Result.Type,
    ) async throws -> Result {
        let uri = URI(string: self.baseURL + path + query)
        var headers = HTTPHeaders()
        headers.bearerAuthorization = BearerAuthorization(token: self.token)
        let response = try await self.client.send(method, headers: headers, to: uri) { request in
            if let body { try request.content.encode(AnyEncodable(body), as: .json) }
        }
        let envelope = try response.content.decode(Envelope<Result>.self)
        guard envelope.success, let result = envelope.result else {
            let reason = envelope.errors.map(\.message).joined(separator: "; ")
            throw Failure(description: reason.isEmpty ? "Cloudflare answered \(response.status.code)." : reason)
        }
        return result
    }

    func verifyToken() async throws {
        let status = try await self.call(.GET, "/user/tokens/verify", as: TokenStatus.self)
        guard status.status == "active" else { throw Failure(description: "The token is \(status.status).") }
    }

    /// The zone a hostname belongs to: `attic.smithfamily.net` → `smithfamily.net`.
    func zone(for hostname: String) async throws -> Zone {
        let zones = try await self.call(.GET, "/zones", query: "?per_page=50", as: [Zone].self)
        guard let zone = zones.filter({ hostname == $0.name || hostname.hasSuffix("." + $0.name) }).max(by: { $0.name.count < $1.name.count })
        else { throw Failure(description: "The token can't see a zone for \(hostname). Give it Zone · Read on that domain.") }
        return zone
    }

    func createTunnel(account: String, name: String) async throws -> Tunnel {
        try await self.call(.POST, "/accounts/\(account)/cfd_tunnel", body: ["name": name, "config_src": "cloudflare"], as: Tunnel.self)
    }

    func tunnelToken(account: String, tunnel: String) async throws -> String {
        try await self.call(.GET, "/accounts/\(account)/cfd_tunnel/\(tunnel)/token", as: String.self)
    }

    func deleteTunnel(account: String, tunnel: String) async throws {
        _ = try await self.call(.DELETE, "/accounts/\(account)/cfd_tunnel/\(tunnel)", as: Tunnel.self)
    }

    /// Drops the tunnel's stale connections, which otherwise keep it from being deleted.
    func cleanUpConnections(account: String, tunnel: String) async throws {
        _ = try await self.call(.DELETE, "/accounts/\(account)/cfd_tunnel/\(tunnel)/connections", as: Empty.self)
    }

    struct Ingress: Encodable, Sendable {
        var hostname: String?
        var path: String?
        var service: String
    }

    struct TunnelConfig: Encodable, Sendable {
        var config: Inner
        struct Inner: Encodable, Sendable {
            var ingress: [Ingress]
        }
    }

    /// Everything goes to Attic except the admin console, setup and dev pages, which stay
    /// home-only even if Attic itself were misconfigured.
    /// Short domains only pass `/` and `/<code>` through.
    static func ingress(hostname: String, origin: String, shortHosts: [String] = []) -> [Ingress] {
        var rules = [
            Ingress(hostname: hostname, path: "^/(admin|setup|_dev)(/.*)?$", service: "http_status:404"),
            Ingress(hostname: hostname, path: nil, service: origin),
        ]
        for shortHost in shortHosts {
            rules.append(Ingress(hostname: shortHost, path: ShortLinks.pathPattern, service: origin))
            rules.append(Ingress(hostname: shortHost, path: nil, service: "http_status:404"))
        }
        rules.append(Ingress(hostname: nil, path: nil, service: "http_status:404"))
        return rules
    }

    func configureTunnel(account: String, tunnel: String, ingress: [Ingress]) async throws {
        _ = try await self.call(.PUT, "/accounts/\(account)/cfd_tunnel/\(tunnel)/configurations",
                                body: TunnelConfig(config: .init(ingress: ingress)), as: Empty.self)
    }

    struct NewRecord: Encodable, Sendable {
        var type = "CNAME"
        var name: String
        var content: String
        var proxied = true
        var comment = "Attic"
    }

    func createCNAME(zone: String, name: String, tunnel: String) async throws -> DNSRecord {
        try await self.call(.POST, "/zones/\(zone)/dns_records",
                            body: NewRecord(name: name, content: "\(tunnel).cfargotunnel.com"), as: DNSRecord.self)
    }

    func deleteRecord(zone: String, record: String) async throws {
        _ = try await self.call(.DELETE, "/zones/\(zone)/dns_records/\(record)", as: DNSRecord.self)
    }
}

/// Lets `call` take any Encodable body.
private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: any Encoder) throws { try self.value.encode(to: encoder) }
}

/// Step 07: creates the tunnel, routes and DNS record, starts the connector, and tests the
/// paths from outside. If any step fails, it removes what it created.
struct CloudflareProvisioner {
    struct Event: Encodable, Sendable {
        var time: String
        var area: String
        var text: String
        var ok: Bool
    }

    var app: Application
    var api: CloudflareAPI
    var events: [Event] = []

    init(app: Application, api: CloudflareAPI) {
        self.app = app
        self.api = api
    }

    mutating func log(_ area: String, _ text: String, ok: Bool = true) {
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        self.events.append(Event(time: time, area: area, text: text, ok: ok))
    }

    /// Returns the settings to save, or throws after rolling back.
    mutating func provision(hostname: String, tunnelName: String = "attic") async throws -> ServerSettings.CloudflareSettings {
        try await self.api.verifyToken()
        self.log("token", "verified")
        let zone = try await self.api.zone(for: hostname)
        self.log("zone", "\(zone.name)")
        let tunnel = try await self.api.createTunnel(account: zone.account.id, name: tunnelName)
        self.log("tunnel", "created \(tunnel.name) · \(tunnel.id.prefix(4))…\(tunnel.id.suffix(4))")
        do {
            let origin = "http://127.0.0.1:\(self.app.attic.httpPort)"
            try await self.api.configureTunnel(account: zone.account.id, tunnel: tunnel.id,
                                               ingress: CloudflareAPI.ingress(hostname: hostname, origin: origin))
            self.log("ingress", "\(hostname)  /admin /setup → 404, everything else → attic")
            let record = try await self.api.createCNAME(zone: zone.id, name: hostname, tunnel: tunnel.id)
            self.log("dns", "CNAME \(hostname) → tunnel")
            do {
                let connector = try await self.api.tunnelToken(account: zone.account.id, tunnel: tunnel.id)
                return try ServerSettings.CloudflareSettings(
                    sealedToken: self.app.identity.seal(self.api.token),
                    accountID: zone.account.id,
                    zoneID: zone.id,
                    zoneName: zone.name,
                    hostname: hostname,
                    tunnelID: tunnel.id,
                    tunnelName: tunnel.name,
                    tunnelCreatedByAttic: true,
                    dnsRecordID: record.id,
                    sealedTunnelToken: self.app.identity.seal(connector),
                )
            } catch {
                try? await self.api.deleteRecord(zone: zone.id, record: record.id)
                throw error
            }
        } catch {
            self.log("rollback", "removed tunnel \(tunnel.name)", ok: false)
            try? await self.api.deleteTunnel(account: zone.account.id, tunnel: tunnel.id)
            throw error
        }
    }

    /// Tests the public paths through Cloudflare once the connector is running.
    mutating func verify(hostname: String) async -> Bool {
        var allGood = true
        for (path, expected) in [("/files/check", [404, 410]), ("/mcp", [401, 405]), ("/admin", [404])] {
            let status = try? await self.app.client.get(URI(string: "https://\(hostname)\(path)")).status.code
            let ok = status.map { expected.contains(Int($0)) } ?? false
            allGood = allGood && ok
            self.log("verify", "\(path) \(status.map(String.init) ?? "no answer")", ok: ok)
        }
        return allGood
    }
}
