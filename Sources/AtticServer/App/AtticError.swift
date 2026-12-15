import AtticAPI
import Vapor

/// Every error the API returns on purpose. The error middleware turns it into an
/// `APIErrorBody` with the right status.
public struct AtticError: AbortError, DebuggableError {
    public var code: APIErrorCode
    public var reason: String
    public var item: ItemDTO?

    public init(_ code: APIErrorCode, _ reason: String, item: ItemDTO? = nil) {
        self.code = code
        self.reason = reason
        self.item = item
    }

    public var status: HTTPResponseStatus {
        switch self.code {
        case .badRequest, .invalidName, .hashMismatch, .uploadIncomplete: .badRequest
        case .notAuthenticated, .twoFactorRequired, .passwordRequired, .identityNotLinked: .unauthorized
        case .forbidden, .linksDisabled: .forbidden
        case .notFound: .notFound
        case .nameTaken, .versionConflict: .conflict
        case .anchorExpired: .gone
        case .quotaExceeded, .volumeFull: .insufficientStorage
        case .rateLimited: .tooManyRequests
        case .internalError: .internalServerError
        }
    }

    public var identifier: String { self.code.rawValue }

    public static func notFound(_ what: String = "Item") -> AtticError {
        AtticError(.notFound, "\(what) not found.")
    }

    public static let forbidden = AtticError(.forbidden, "You don't have permission to do that.")
    public static let unauthenticated = AtticError(.notAuthenticated, "Sign in required.")
}

/// Answers API requests with `APIErrorBody` JSON. Web pages get Vapor's default handling.
struct APIErrorMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch {
            guard request.url.path.hasPrefix("/api/") || request.url.path == "/mcp" else { throw error }
            let body: APIErrorBody
            let status: HTTPResponseStatus
            switch error {
            case let error as AtticError:
                body = APIErrorBody(error: error.code, reason: error.reason, item: error.item)
                status = error.status
            case let error as any AbortError:
                body = APIErrorBody(error: Self.code(for: error.status), reason: error.reason)
                status = error.status
            case is DecodingError:
                body = APIErrorBody(error: .badRequest, reason: "The request body is not valid.")
                status = .badRequest
            default:
                request.logger.report(error: error)
                // Shown in the console's health panel: the container log isn't at hand for most.
                await request.application.recentErrors.add("\(request.method) \(request.url.path): \(String(reflecting: error))")
                body = APIErrorBody(error: .internalError, reason: "Something went wrong on the server.")
                status = .internalServerError
            }
            let response = Response(status: status)
            try response.content.encode(body, as: .json)
            if status == .unauthorized, request.url.path == "/mcp" {
                // Points MCP clients at the OAuth metadata so they can sign in.
                let base = OAuthController.issuer(for: request)
                response.headers.replaceOrAdd(
                    name: .wwwAuthenticate,
                    value: "Bearer resource_metadata=\"\(base)/.well-known/oauth-protected-resource\"",
                )
            }
            return response
        }
    }

    static func code(for status: HTTPResponseStatus) -> APIErrorCode {
        switch status.code {
        case 401: .notAuthenticated
        case 403: .forbidden
        case 404: .notFound
        case 409: .versionConflict
        case 410: .anchorExpired
        case 429: .rateLimited
        case 507: .quotaExceeded
        case 400..<500: .badRequest
        default: .internalError
        }
    }
}
