import AtticAPI
import Fluent
import Vapor

/// The web app's Server pages (admins only): people, settings, network, sign-in methods, storage and moving the server.
///
/// Registered under `/api/v1`; routes go under `web/` unless the apps' API already has
/// what the page needs. Cookie-signed changes need `X-Attic-Web` (the web app always sends it).
struct AdminWebAPIController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        _ = routes.grouped("web")
    }

    /// Open Graph tags put into the app's page for addresses that need them before any
    /// script runs. Checked in order; the first that answers wins.
    static let headProviders: [SPA.HeadProvider] = []
}
