import Foundation
import Vapor

/// The React web app (built from `web/` into `Resources/Web`). Vapor serves its files, and
/// any page address the server doesn't answer itself gets `index.html`, where the app's
/// router takes over.
///
/// Apps that draw link previews (iMessage, Slack) don't run scripts, so pages that need
/// Open Graph tags get them put into `index.html` here: each `SPA.HeadProvider` looks at the
/// address and returns tags for it, or nil.
enum SPA {
    typealias HeadProvider = @Sendable (Request) async throws -> String?

    /// Where `index.html` keeps a place for the tags.
    static let headMarker = "<!--attic-head-->"

    static func directory(_ app: Application) -> String {
        ResourcePaths.directory(app) + "Web/"
    }

    /// Paths that are never pages: a miss there is a real 404, not the app. (`/oauth/` isn't
    /// one: the MCP consent page is the app's `/oauth/consent`; the OAuth endpoints are routes.)
    static let serverPrefixes = ["/api/", "/auth/", "/.well-known/", "/mcp", "/s/", "/_dev/"]

    /// Served when `Resources/Web` has no build (running from source, and the tests): the
    /// head tags still go in, and the page says how to get the app.
    static let unbuiltIndex = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="robots" content="noindex">
      <title>Attic</title>
      \(headMarker)
    </head>
    <body>
      <div id="root"><p>The web app isn't built. Run <code>npm run build</code> in <code>web/</code>, \
    or <code>npm run dev</code> there and open its address.</p></div>
    </body>
    </html>
    """

    static func isServerPath(_ path: String) -> Bool {
        self.serverPrefixes.contains { path.hasPrefix($0) || path + "/" == $0 }
    }
}

extension Application {
    private struct SPAHeadProvidersKey: StorageKey {
        typealias Value = [SPA.HeadProvider]
    }

    /// Head tags for pages that need them before any script runs (share links).
    var spaHeadProviders: [SPA.HeadProvider] {
        get { self.storage[SPAHeadProvidersKey.self] ?? [] }
        set { self.storage[SPAHeadProvidersKey.self] = newValue }
    }
}

struct SPAController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {
        routes.get(use: self.page)
        routes.get("**", use: self.page)
    }

    @Sendable
    func page(req: Request) async throws -> Response {
        let path = req.url.path
        if SPA.isServerPath(path) { throw Abort(.notFound) }
        // A missing script or picture is a 404, not the app.
        if path.hasPrefix("/assets/") || (path.split(separator: "/").last?.contains(".") ?? false) { throw Abort(.notFound) }

        let indexPath = SPA.directory(req.application) + "index.html"
        var html = (try? String(contentsOfFile: indexPath, encoding: .utf8)) ?? SPA.unbuiltIndex
        var head = ""
        for provider in req.application.spaHeadProviders {
            if let tags = try await provider(req) {
                head = tags
                break
            }
        }
        if !head.isEmpty { html = html.replacingOccurrences(of: SPA.headMarker, with: head) }

        var headers = HTTPHeaders()
        headers.contentType = .html
        // The page names the current build's scripts, so it's checked each time.
        headers.replaceOrAdd(name: .cacheControl, value: "no-cache")
        return Response(status: .ok, headers: headers, body: .init(string: html))
    }
}

/// The built app's scripts and styles have their content hash in the name, so they can be
/// kept for good.
struct ImmutableAssetsMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        if request.url.path.hasPrefix("/assets/"), response.status == .ok {
            response.headers.replaceOrAdd(name: .cacheControl, value: "public, max-age=31536000, immutable")
        }
        return response
    }
}

extension LinkPreview.OpenGraph {
    /// The tags as HTML for `index.html`'s head.
    var html: String {
        func meta(_ attribute: String, _ name: String, _ value: String) -> String {
            "<meta \(attribute)=\"\(name)\" content=\"\(value.htmlEscaped)\">"
        }
        var lines = [
            meta("property", "og:type", self.type),
            meta("property", "og:site_name", self.siteName),
            meta("property", "og:title", self.title),
            meta("property", "og:description", self.description),
            meta("property", "og:url", self.url),
            meta("property", "og:image", self.image),
            meta("property", "og:image:type", "image/jpeg"),
        ]
        if let width = self.imageWidth, let height = self.imageHeight {
            lines.append(meta("property", "og:image:width", String(width)))
            lines.append(meta("property", "og:image:height", String(height)))
        }
        lines += [
            meta("property", "og:image:alt", self.imageAlt),
            meta("name", "twitter:card", "summary_large_image"),
            meta("name", "twitter:title", self.title),
            meta("name", "twitter:description", self.description),
            meta("name", "twitter:image", self.image),
        ]
        return lines.joined(separator: "\n  ")
    }
}

extension String {
    /// Safe inside an HTML attribute or text.
    var htmlEscaped: String {
        var result = ""
        result.reserveCapacity(self.count)
        for character in self {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }
}
