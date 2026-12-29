import Hummingbird

/// Only the frontend that started this server may talk to it, not any program or web page on the machine.
struct AccessToken: RouterMiddleware {
    let value: String

    init() {
        value = (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 36) }.joined()
    }

    func handle(
        _ request: Request, context: ServerContext, next: (Request, ServerContext) async throws -> Response
    ) async throws -> Response {
        guard let sent = request.headers[.authorization], matches(sent) else {
            throw APIError(status: .unauthorized, code: "unauthorized", message: "The access token is missing or wrong.")
        }
        return try await next(request, context)
    }

    /// Takes the same time wherever the first wrong character is.
    private func matches(_ sent: String) -> Bool {
        let expected = Array("Bearer \(value)".utf8), sent = Array(sent.utf8)
        guard sent.count == expected.count else { return false }
        return zip(sent, expected).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
