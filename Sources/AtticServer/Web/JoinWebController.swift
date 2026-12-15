import Vapor

/// An invite or sign-in code opened in a browser: `/join/<code>`. The page is the web app's
/// now (see `JoinAPI` for what it calls), so nothing is registered here; the type stays for
/// `routes.swift`.
struct JoinWebController: RouteCollection {
    func boot(routes _: any RoutesBuilder) throws {}
}
