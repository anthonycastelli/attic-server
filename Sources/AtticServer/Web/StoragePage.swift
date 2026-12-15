import Vapor

/// `/storage` is the React app's page now; its data comes from `GET /api/v1/web/storage`
/// (`FilesWebAPIController`). Kept so `routes.swift` can still register it.
struct StoragePageController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {}
}
