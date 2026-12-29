import Foundation
import JarvisCore
import NIOCore

/// Everything the server says, to every frontend that listens.
@MainActor
final class EventHub {
    /// A frontend this many lines behind isn't reading any more.
    private static let backlog = 2_000

    private var listeners: [UUID: AsyncStream<ByteBuffer>.Continuation] = [:]

    /// `opening` brings a frontend that just connected up to date.
    func listen(opening: [any ServerEvent]) -> AsyncStream<ByteBuffer> {
        let (lines, listener) = AsyncStream.makeStream(of: ByteBuffer.self, bufferingPolicy: .bufferingOldest(Self.backlog))
        let id = UUID()
        listener.onTermination = { [weak self] _ in
            Task { @MainActor in self?.listeners[id] = nil }
        }
        listeners[id] = listener
        opening.forEach { deliver($0, to: [listener]) }
        return lines
    }

    func send(_ event: any ServerEvent) {
        deliver(event, to: Array(listeners.values))
    }

    private func deliver(_ event: any ServerEvent, to listeners: [AsyncStream<ByteBuffer>.Continuation]) {
        guard !listeners.isEmpty else { return }
        do {
            let line = try event.line()
            for listener in listeners {
                // It connects again and starts from the current state, which beats missing a line.
                if case .dropped = listener.yield(line) { listener.finish() }
            }
        } catch {
            jlog("Jarvis server: couldn't encode a \(type(of: event).type) event: \(error)")
        }
    }
}
