import AtticAPI
import Fluent
import Vapor

/// The web app's open pages and Account: share links, file requests, joining from an invite, OAuth consent and the Account page.
///
/// Registered under `/api/v1`; routes go under `web/` unless the apps' API already has
/// what the page needs. Cookie-signed changes need `X-Attic-Web` (the web app always sends it).
///
/// - `web/links/:token` (and `/items/:id`, `/unlock`): a share link's page, `ShareLinkAPI`.
/// - `web/join/:code`: joining from an invite, `JoinAPI`.
/// - `web/oauth/consent`: an MCP client asking to connect, `OAuthConsentAPI`.
/// - `web/account` (and `/short-link`): the Account page, `AccountAPI`.
struct ShareWebAPIController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        let web = routes.grouped("web")
        ShareLinkAPI().boot(web)
        JoinAPI().boot(web)
        OAuthConsentAPI().boot(web)
        AccountAPI().boot(web)
    }

    /// Open Graph tags put into the app's page for addresses that need them before any
    /// script runs. Checked in order; the first that answers wins.
    static let headProviders: [SPA.HeadProvider] = [ShareLinkAPI.head]
}
