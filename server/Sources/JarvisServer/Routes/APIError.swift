import Hummingbird
import NIOCore

/// A refused request. `message` can be shown to the user as it is.
struct APIError: HTTPResponseError {
    let status: HTTPResponse.Status
    let code: String
    let message: String

    static func invalid(_ message: String) -> APIError {
        APIError(status: .badRequest, code: "invalid_request", message: message)
    }

    static func notFound(_ message: String) -> APIError {
        APIError(status: .notFound, code: "not_found", message: message)
    }

    static let noSession = APIError(status: .conflict, code: "no_session", message: "Jarvis isn't running.")

    func response(from request: Request, context: some RequestContext) throws -> Response {
        var response = try ErrorPayload(error: .init(code: code, message: message)).response(from: request, context: context)
        response.status = status
        return response
    }
}

private struct ErrorPayload: ResponseEncodable {
    struct Details: Encodable { let code: String, message: String }
    let error: Details
}

/// Gives the framework's own errors the shape every other error has.
struct UniformErrors: RouterMiddleware {
    func handle(
        _ request: Request, context: ServerContext, next: (Request, ServerContext) async throws -> Response
    ) async throws -> Response {
        do {
            return try await next(request, context)
        } catch let error as HTTPError {
            let code = error.status.reasonPhrase.lowercased().replacing(" ", with: "_")
            throw APIError(status: error.status, code: code, message: error.body ?? error.status.reasonPhrase)
        } catch is NIOTooManyBytesError {
            throw APIError(status: .contentTooLarge, code: "content_too_large", message: "That is too much data at once.")
        }
    }
}
