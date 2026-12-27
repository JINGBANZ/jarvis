import Foundation
import Hummingbird
import JarvisCore

struct SessionsPayload: ResponseEncodable {
    struct Session: Encodable { let id: String, label: String, live: Bool }
    let sessions: [Session]
}

struct ActivityPayload: ResponseEncodable {
    struct Entry: Encodable {
        let time: String
        let message: String
        /// Markdown that came with a reply.
        let detail: String?
        let diagram: DiagramPayload?
        /// The name of a screenshot to fetch.
        let image: String?
    }
    let entries: [Entry]
}

/// Reading happens off the main actor, because a long session's files would hold up a live one.
extension JarvisService {
    /// Once a session ends, it is a past one like any other.
    private var store: SessionStore {
        SessionStore(base: artifacts.logDirectory(), current: session == nil ? nil : artifacts.currentSessionDir)
    }

    nonisolated func history() async -> SessionsPayload {
        SessionsPayload(sessions: await store.listSessions().map { .init(id: $0.id, label: $0.label, live: $0.isCurrent) })
    }

    nonisolated func activity(in id: String) async throws -> ActivityPayload {
        let store = await store
        return ActivityPayload(entries: store.entries(for: try store.session(id)).map { entry, image in
            let detail = entry.response?.detail
            return .init(time: entry.time, message: entry.response?.hint ?? entry.message, detail: detail,
                         diagram: detail.flatMap { ReplyDetail(markdown: $0) }?.diagram.map(DiagramPayload.init),
                         image: image == nil ? nil : entry.imageFile)
        })
    }

    nonisolated func image(_ name: String, in id: String) async throws -> Data {
        let store = await store
        guard let image = store.screenshot(name, in: try store.session(id)) else {
            throw APIError.notFound("There is no such screenshot.")
        }
        return image
    }

    nonisolated func export(_ id: String) async throws -> String {
        let store = await store
        let session = try store.session(id)
        return ActivityHistoryExporter.export(
            session: session, entries: store.entries(for: session), format: .markdown,
            includeScreenshots: false, jarvisResponsesOnly: false).text
    }

    /// Keeps the live session and any still writing its last lines. Not off the main actor, where a session
    /// could start in the middle of it.
    func clearHistory() {
        store.clearHistory(preserving: artifacts.protectedAuditDirectories())
    }
}

private extension SessionStore {
    func session(_ id: String) throws -> Session {
        guard let session = listSessions().first(where: { $0.id == id }) else {
            throw APIError.notFound("There is no such session.")
        }
        return session
    }
}
