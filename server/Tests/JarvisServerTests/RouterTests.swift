import Foundation
import Hummingbird
import HummingbirdTesting
import JarvisCore
import Testing
@testable import JarvisServer

/// The routes with a real service behind them, on settings and folders of their own. One at a time, because
/// a new session takes over the process's one `ActivityLog`.
@MainActor
@Suite(.serialized) struct RouterTests {
    private struct Failure: Decodable {
        struct Details: Decodable { let code: String, message: String }
        let error: Details
    }

    private let suite = "jarvis-server-tests-\(UUID().uuidString)"

    private func call(
        _ method: HTTPRequest.Method, _ path: String, _ body: String? = nil, authorized: Bool = true,
        on service: JarvisService
    ) async throws -> TestResponse {
        let token = AccessToken()
        let app = Application(router: makeRouter(service, token: token))
        return try await app.test(.router) { client in
            try await client.execute(
                uri: path, method: method, headers: authorized ? [.authorization: "Bearer \(token.value)"] : [:],
                body: body.map { ByteBuffer(string: $0) })
        }
    }

    private func withService(_ run: (JarvisService) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let service = JarvisService(defaults: defaults, dataDirectory: folder)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            try await run(service)
        } catch {
            await service.shutDown()
            throw error
        }
        await service.shutDown()
    }

    private func code(_ response: TestResponse) throws -> String {
        try JSONDecoder().decode(Failure.self, from: Data(response.body.readableBytesView)).error.code
    }

    private func fields(_ response: TestResponse) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any])
    }

    @Test func nothingAnswersWithoutTheToken() async throws {
        try await withService { service in
            for path in ["/health", "/settings", "/nowhere"] {
                let response = try await call(.get, path, authorized: false, on: service)
                #expect(response.status == .unauthorized)
                #expect(try code(response) == "unauthorized")
            }
            #expect(try await call(.get, "/health", on: service).status == .noContent)
        }
    }

    @Test func everyRefusalHasTheSameShape() async throws {
        try await withService { service in
            let now = Date().timeIntervalSince1970
            for (method, path, body, status, expected) in [
                (.get, "/nowhere", nil, .notFound, "not_found"),
                (.post, "/session/ask", #"{"kind":"hint"}"#, .conflict, "no_session"),
                (.post, "/session/ask", #"{"kind":"joke"}"#, .badRequest, "invalid_request"),
                (.post, "/session/audio/me?at=\(now)", "abcd", .conflict, "no_session"),
                (.post, "/session/audio/me?at=5", "abcd", .badRequest, "invalid_request"),
                (.post, "/session/audio/me?at=\(now)", "abc", .badRequest, "invalid_request"),
                (.post, "/session/audio/me?at=\(now)", String(repeating: "a", count: 2 << 20), .contentTooLarge, "content_too_large"),
                (.post, "/session/screens/\(UUID())", #"{"image":"bm90IGEganBlZw=="}"#, .badRequest, "invalid_request"),
                (.post, "/session/screens/\(UUID())", "{}", .notFound, "not_found"),
                (.put, "/credentials/openAIAPIKey", #"{"key":"a\nb"}"#, .badRequest, "invalid_request"),
                (.put, "/credentials/other", #"{"key":"a"}"#, .notFound, "not_found"),
                (.get, "/sessions/..%2f..", nil, .notFound, "not_found"),
            ] as [(HTTPRequest.Method, String, String?, HTTPResponse.Status, String)] {
                let response = try await call(method, path, body, on: service)
                #expect(response.status == status, "\(method) \(path)")
                #expect(try code(response) == expected, "\(method) \(path)")
            }
        }
    }

    @Test func aChangeAnswersWithAllSettings() async throws {
        try await withService { service in
            let response = try await call(
                .patch, "/settings", #"{"save_conversations":true,"transcription":{"keywords":["gRPC"]}}"#, on: service)
            let settings = try fields(response)
            #expect(settings["save_conversations"] as? Bool == true)
            #expect((settings["transcription"] as? [String: Any])?["keywords"] as? [String] == ["gRPC"])
            #expect(settings["needs_key"] as? Bool == true)
        }
    }

    @Test func aRefusedChangeChangesNothing() async throws {
        try await withService { service in
            let before = try await call(.get, "/settings", on: service).body
            for patch in [
                #"{"save_conversations":true,"route":[]}"#,
                #"{"save_conversations":true,"route":[{"provider":"openai","model":"none"}]}"#,
                #"{"save_conversations":true,"transcription":{"model":"none"}}"#,
                #"{"save_conversations":true,"references":{"sources":["/no/such/file"]}}"#,
                #"{"effort":"most"}"#,
            ] {
                #expect(try await call(.patch, "/settings", patch, on: service).status == .badRequest, "\(patch)")
            }
            #expect(try await call(.get, "/settings", on: service).body == before)
        }
    }

    @Test func anEndedSessionIsDeletedWithTheRest() async throws {
        try await withService { service in
            let audit = service.artifacts.beginNewSession()
            audit.record(.heard(speaker: .them, text: "Hello"), at: Date())
            await audit.close()
            let id = try #require(service.artifacts.currentSessionDir?.lastPathComponent)
            #expect(String(buffer: try await call(.get, "/sessions", on: service).body).contains(id))
            #expect(try await call(.delete, "/sessions", on: service).status == .noContent)
            #expect(try fields(try await call(.get, "/sessions", on: service))["sessions"] as? [String] == [])
        }
    }

    @Test func onlyScreenshotsAreReadFromASession() async throws {
        try await withService { service in
            let audit = service.artifacts.beginNewSession()
            audit.record(.heard(speaker: .them, text: "Hello"), at: Date())
            await audit.close()
            let folder = try #require(service.artifacts.currentSessionDir)
            try Data("picture".utf8).write(to: folder.appendingPathComponent("shot-1.jpg"))
            let images = "/sessions/\(folder.lastPathComponent)/images"
            #expect(String(buffer: try await call(.get, "\(images)/shot-1.jpg", on: service).body) == "picture")
            for name in ["shot-2.jpg", "jarvis-activity.jsonl", "..%2f..%2fopenai-api-key"] {
                #expect(try await call(.get, "\(images)/\(name)", on: service).status == .notFound, "\(name)")
            }
        }
    }

    @Test func aSavedKeyIsNeverReadBack() async throws {
        try await withService { service in
            #expect(try await call(.put, "/credentials/geminiAPIKey", #"{"key":" secret-key "}"#, on: service).status == .noContent)
            #expect(service.secrets.apiKey(for: .geminiAPIKey) == "secret-key")
            let settings = try await call(.get, "/settings", on: service).body
            #expect(!String(buffer: settings).contains("secret"))
            #expect(String(buffer: settings).contains("geminiAPIKey"))
        }
    }
}
