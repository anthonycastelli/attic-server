import Vapor

/// With a domain for home, once setup is done, a browser that opens a page on the
/// plain-HTTP port is sent to the domain's HTTPS address, which has a real certificate.
/// With the server's own name, plain HTTP is the home address, so nothing moves.
/// The API stays reachable on HTTP for health checks and the HTTPS front itself, which
/// connects from this machine.
struct HTTPSRedirectMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard request.method == .GET || request.method == .HEAD, !Web.isHTTPS(request), !Self.isFromThisMachine(request)
        else { return try await next.respond(to: request) }
        let settings = try await request.settings.current()
        guard let target = Self.target(path: request.url.path, query: request.url.query, settings: settings)
        else { return try await next.respond(to: request) }
        return request.redirect(to: target, redirectType: .permanent)
    }

    static func isFromThisMachine(_ request: Request) -> Bool {
        guard let peer = request.remoteAddress?.ipAddress else { return true }
        return peer == "::1" || peer.hasPrefix("127.")
    }

    /// The HTTPS address for a page, or nil to answer here.
    static func target(path: String, query: String?, settings: ServerSettings) -> String? {
        // A proxy of the person's own may not say it used HTTPS: sending it back to itself
        // would loop, so only a domain's address counts.
        guard settings.setupComplete, settings.homeNetworkMode == .domain,
              let lan = settings.lanURL, lan.hasPrefix("https://") else { return nil }
        for prefix in ["/api/", "/mcp", "/.well-known/"] where path.hasPrefix(prefix) { return nil }
        let base = lan.hasSuffix("/") ? String(lan.dropLast()) : lan
        return base + path + (query.map { "?" + $0 } ?? "")
    }
}
