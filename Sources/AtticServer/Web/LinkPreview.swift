import AtticAPI
import Foundation
import Vapor

/// What iMessage, Slack and other apps show for a share link: the Open Graph tags in the
/// page's head, which point at a picture from `PreviewImages`.
enum LinkPreview {
    /// The tags `SPA` puts into the web app's page when an address has them.
    struct OpenGraph: Encodable, Equatable {
        var title: String
        var description: String
        var url: String
        var image: String
        var imageAlt: String
        /// The picture's size: a card's is fixed; a photo or video frame keeps its own shape,
        /// so its size is known once it's drawn, and left out until then.
        var imageWidth: Int? = PreviewCard.width
        var imageHeight: Int? = PreviewCard.height
        var siteName = "Attic"
        var type = "website"
    }

    /// The picture's address within the link: `/files/<token>/preview.jpg`, or
    /// `/files/<token>/i/<item>/preview.jpg` for something inside a shared folder.
    static func imagePath(token: String, itemID: UUID?) -> String {
        itemID.map { "/files/\(token)/i/\($0.uuidString)/preview.jpg" } ?? "/files/\(token)/preview.jpg"
    }

    /// "WAV audio · 4 MB" for a file, "Folder · 12 items" for a folder.
    static func description(kind: ItemKind, name: String, size: Int64, childCount: Int? = nil) -> String {
        if kind == .folder {
            guard let childCount else { return "Folder" }
            return "Folder · \(childCount) \(childCount == 1 ? "item" : "items")"
        }
        return "\(Web.kindDescription(name)) · \(Web.size(size))"
    }

    /// The address the tags' links start with, with no trailing slash: the one share links
    /// are handed out on (remote access, else the home address), else the address this
    /// request came in on. Apps that draw previews need absolute addresses.
    static func baseURL(_ settings: ServerSettings, req: Request) -> String {
        if let url = settings.publicBaseURL?.absoluteString, !url.isEmpty {
            return url.hasSuffix("/") ? String(url.dropLast()) : url
        }
        let scheme = Web.isHTTPS(req) ? "https" : "http"
        let host = req.headers.first(name: .host) ?? "attic.local"
        return "\(scheme)://\(host)"
    }

    /// The tags for a link anyone can open: the item's own name, kind and picture.
    static func tags(name: String, description: String, token: String, itemID: UUID?, base: String) -> OpenGraph {
        let page = itemID.map { "/files/\(token)/i/\($0.uuidString)" } ?? "/files/\(token)"
        return OpenGraph(
            title: name,
            description: description,
            url: base + page,
            image: base + self.imagePath(token: token, itemID: itemID),
            imageAlt: "Preview of \(name)",
        )
    }

    /// The tags for a link with a password or that needs a sign-in: nothing about what it
    /// shares, and a picture that's the same for every such link.
    static func privateTags(token: String, base: String, needsSignIn: Bool) -> OpenGraph {
        OpenGraph(
            title: "A private link – shared from Attic",
            description: needsSignIn ? "Sign in to Attic to open it." : "Open it and enter its password to see what's inside.",
            url: base + "/files/\(token)",
            image: base + self.imagePath(token: token, itemID: nil),
            imageAlt: "Attic",
        )
    }
}
