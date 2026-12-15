import Vapor

/// Server › People used to be pages here; they're the React app's now, with their data
/// from `AdminWebAPIController+People`. Still registered, with no routes of its own.
struct AdminPeopleController: RouteCollection {
    func boot(routes: any RoutesBuilder) throws {}

    static func looksLikeEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
            && !text.contains(" ") && text.count <= 254
    }
}
