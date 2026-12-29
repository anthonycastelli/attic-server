import AtticAPI
import Vapor

/// Unauthenticated: what the apps need to know before signing in, and a liveness check.
struct ServerInfoController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get("server-info", use: self.info)
        routes.get("health", use: self.health)
    }

    @Sendable
    func info(req: Request) async throws -> ServerInfo {
        try await Self.serverInfo(for: req.application)
    }

    static func serverInfo(for app: Application) async throws -> ServerInfo {
        let settings = try await app.settings.current()
        return ServerInfo(
            serverID: app.identity.serverID,
            name: settings.name,
            version: app.attic.version,
            apiVersion: Endpoint.apiVersion,
            lanURL: settings.lanBaseURL,
            remoteURL: settings.remoteBaseURL,
            publicLinksEnabled: settings.publicLinksEnabled,
            mcpEnabled: settings.mcpEnabled,
            lanCertificatePin: settings.lanCertificatePin,
            signInProviders: settings.signInAvailability.apiProviders,
            // The dev server has no Caddy.
            lanSecureURL: app.attic.isDevelopment ? nil : settings.lanSecureURL(httpsPort: app.attic.httpsPort ?? settings.httpsPort),
            passkeys: true,
            features: Self.features,
            latestRelease: await app.serverUpdates.latest?.api,
            lanRootCertificate: Helpers.lanRootCertificate(settings: settings, config: app.attic),
        )
    }

    /// What this server offers beyond the basics. Thumbnails need vips.
    static var features: [String] {
        var features: [ServerFeature] = [
            .contentSearch, .deletedItems, .rewind, .stars, .comments, .notifications, .fileRequests,
            .itemIndex, .storageReport, .galleryLinks, .updates,
        ]
        if Thumbnails.toolsInstalled { features.append(.thumbnails) }
        return features.map(\.rawValue)
    }

    struct Health: Content {
        var status: String
        var serverID: UUID
        var version: String
    }

    @Sendable
    func health(req: Request) async throws -> Health {
        Health(status: "ok", serverID: req.application.identity.serverID, version: req.attic.version)
    }
}
