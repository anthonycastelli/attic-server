import AtticAPI
import Fluent
import Foundation
import Vapor

/// Share links: creating them with the admin's limits, and presenting them.
struct Sharing {
    let app: Application

    var db: any Database { self.app.db }

    func create(_ request: CreateShareLinkRequest, for itemID: UUID, by context: AuthContext) async throws -> ShareLinkRecord {
        let settings = try await self.app.settings.current()
        guard settings.publicLinksEnabled else {
            throw AtticError(.linksDisabled, "Share links are turned off on this server.")
        }
        guard context.user.canSharePublic else {
            throw AtticError(.linksDisabled, "Your account can't create share links. Ask an admin.")
        }
        let (item, _) = try await self.app.store.item(itemID, for: context.userID)
        guard item.parentID != nil || item.kind == .file else {
            throw AtticError(.badRequest, "Your top folder can't be shared by link.")
        }

        let isFileRequest = request.isFileRequest ?? false
        if isFileRequest, item.kind != .folder {
            throw AtticError(.badRequest, "Only a folder can collect files.")
        }
        if let max = request.maxDownloads, max < 1 {
            throw AtticError(.badRequest, "A download limit has to be at least 1.")
        }
        if let days = request.expiresInDays, !(0 ... 36500).contains(days) {
            throw AtticError(.badRequest, "Choose how many days the link lasts, or 0 for never.")
        }
        // A plain public link is reused, so Copy Link twice gives the same URL.
        if request.kind == .public, request.password == nil, request.expiresInDays == nil, !request.requireSignIn,
           !isFileRequest, request.maxDownloads == nil, request.allowDownload
        {
            let existing = try await ShareLinkRecord.query(on: self.db)
                .filter(\.$itemID == itemID)
                .filter(\.$kind == .public)
                .filter(\.$createdBy == context.userID)
                .filter(\.$passwordHash == nil)
                .filter(\.$revokedAt == nil)
                .all()
                .first { $0.isActive() && !$0.requireSignIn && !$0.allowUpload && $0.maxDownloads == nil && $0.allowDownload }
            if let existing { return existing }
        }

        if request.kind == .private {
            guard let password = request.password, password.count >= 6 else {
                throw AtticError(.badRequest, "A private link needs a password of at least 6 characters.")
            }
        }
        let days = LinkPreferences.capped(
            request.expiresInDays ?? (request.kind == .public
                ? LinkPreferences.publicDays(for: context.user, settings: settings)
                : request.kind.defaultExpiryDays),
            settings: settings,
        )

        let link = ShareLinkRecord()
        link.token = RandomToken.shareToken()
        link.shortCode = try await ShortLinks.uniqueCode(on: self.db)
        link.itemID = itemID
        link.createdBy = context.userID
        link.kind = request.kind
        link.expiresAt = days > 0 ? Date().addingTimeInterval(Double(days) * 86400) : nil
        if let password = request.password, !password.isEmpty {
            link.passwordHash = try await self.app.password.async.hash(password)
        }
        link.requireSignIn = request.requireSignIn
        link.allowDownload = request.allowDownload
        link.allowUpload = isFileRequest
        link.downloadCount = 0
        link.maxDownloads = request.maxDownloads
        link.viewCount = 0
        link.uploadCount = 0
        try await link.create(on: self.db)
        // The item now shows the "link active" badge in Finder.
        try await self.app.store.recordChange(item, .upsert, on: self.db)
        await self.app.store.didCommitChanges()
        await self.app.accounts.audit(
            user: context.user,
            action: "link_created",
            detail: "\(isFileRequest ? "file request" : request.kind.rawValue) link to \(item.name)",
        )
        return link
    }

    func revoke(_ linkID: UUID, by context: AuthContext) async throws {
        guard let link = try await ShareLinkRecord.find(linkID, on: self.db) else { throw AtticError.notFound("Link") }
        guard link.createdBy == context.userID || context.user.role.isAdmin else { throw AtticError.forbidden }
        link.revokedAt = Date()
        try await link.update(on: self.db)
        if let item = try await ItemRecord.find(link.itemID, on: self.db) {
            try await self.app.store.recordChange(item, .upsert, on: self.db)
            await self.app.store.didCommitChanges()
        }
        await self.app.accounts.audit(user: context.user, action: "link_revoked", detail: link.token)
    }

    /// `https://<short domain>/<code>` on the short domain its creator picked (or the
    /// default one), otherwise `https://attic.<domain>/files/<token>`, or the home address
    /// until remote access is set up.
    func url(for link: ShareLinkRecord, shortLinkChoice: String?) async throws -> (URL, isHomeOnly: Bool) {
        let settings = try await self.app.settings.current()
        if let short = settings.shortLinkBaseURL(choice: shortLinkChoice), let code = link.shortCode {
            return (short.appending(path: code), false)
        }
        if let remote = settings.remoteBaseURL {
            return (remote.appending(path: Endpoint.sharePage(link.token)), false)
        }
        let home = settings.lanBaseURL ?? URL(string: ServerSettings.homeHTTPURL(host: "attic.local", port: self.app.attic.httpPort))!
        return (home.appending(path: Endpoint.sharePage(link.token)), true)
    }

    func dtos(_ links: [ShareLinkRecord]) async throws -> [ShareLinkDTO] {
        let items = try await ItemRecord.query(on: self.db).filter(\.$id ~~ links.map(\.itemID)).all()
        let users = try await UserRecord.query(on: self.db).filter(\.$id ~~ links.map(\.createdBy)).all()
        var result: [ShareLinkDTO] = []
        for link in links {
            let creator = users.first { $0.id == link.createdBy }
            let (url, homeOnly) = try await self.url(for: link, shortLinkChoice: creator?.shortLinkDomain)
            try result.append(ShareLinkDTO(
                id: link.requireID(),
                token: link.token,
                url: url,
                itemID: link.itemID,
                itemName: items.first { $0.id == link.itemID }?.name ?? "",
                kind: link.kind,
                createdBy: users.first { $0.id == link.createdBy }?.displayName ?? "",
                createdAt: link.createdAt ?? Date(),
                expiresAt: link.expiresAt,
                hasPassword: link.passwordHash != nil,
                requireSignIn: link.requireSignIn,
                allowDownload: link.allowDownload,
                downloadCount: link.downloadCount,
                revokedAt: link.revokedAt,
                isHomeOnly: homeOnly,
                maxDownloads: link.maxDownloads,
                viewCount: link.viewCount,
                lastViewedAt: link.lastViewedAt,
                lastViewedCountry: link.lastViewedCountry,
                isFileRequest: link.allowUpload,
                uploadCount: link.uploadCount,
            ))
        }
        return result
    }
}

extension Application {
    var sharing: Sharing { Sharing(app: self) }
}

extension Request {
    var sharing: Sharing { self.application.sharing }
}
