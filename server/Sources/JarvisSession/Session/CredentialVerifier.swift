import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import JarvisCore

/// Lists models (Deepgram: describes the token) because each vendor answers that without spending inference. Gemini's key goes in
/// the `x-goog-api-key` header, not the `key` query parameter, so the secret never enters a URL.
public struct CredentialVerifier: Sendable {
    private static let timeout: TimeInterval = 10

    /// Never closed: on Linux, Foundation crashes when a session that made an HTTPS request goes away.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        // One check must not see what another one left behind.
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    public init() {}

    public func check(_ credential: Credential, key: String) async -> CredentialCheck.Verdict {
        var request: URLRequest
        switch credential {
        case .openAIAPIKey:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .geminiAPIKey:
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .deepgramAPIKey:
            request = URLRequest(url: URL(string: "https://api.deepgram.com/v1/auth/token")!)
            request.setValue(DeepgramLiveSession.authorizationValue(apiKey: key), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = Self.timeout
        do {
            let (data, response) = try await Self.session.data(for: request.allowingFakeProvider)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return CredentialCheck.verdict(for: credential, httpStatus: status, body: data)
        } catch {
            return CredentialCheck.verdict(for: credential, transportError: error)
        }
    }
}
