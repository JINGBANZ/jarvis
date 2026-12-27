import Foundation
import JarvisCore

/// Asks the frontend for each picture and waits for its answer.
///
/// `@unchecked Sendable`: `lock` guards the mutable state.
final class RequestedScreenCapture: ScreenCapturing, @unchecked Sendable {
    enum Request { case wanted(UUID), cancelled(UUID) }

    /// The pictures every attempt of one session is waiting for.
    private final class Exchange: @unchecked Sendable {
        let lock = NSLock()
        var waiting: [UUID: (DispatchSemaphore, ScreenSnapshot?)] = [:]
        let send: @Sendable (Request) -> Void
        init(send: @escaping @Sendable (Request) -> Void) { self.send = send }
    }

    private static let patience: DispatchTimeInterval = .seconds(5)

    private let exchange: Exchange
    private var current: UUID?
    private var isCancelled = false

    convenience init(send: @escaping @Sendable (Request) -> Void) {
        self.init(exchange: Exchange(send: send))
    }

    private init(exchange: Exchange) { self.exchange = exchange }

    func makeAttemptCapture() -> any ScreenCapturing { RequestedScreenCapture(exchange: exchange) }

    func capture(_ selection: ScreenCaptureSelection) -> ScreenSnapshot? {
        let id = UUID()
        let arrived = DispatchSemaphore(value: 0)
        let isWanted = exchange.lock.withLock {
            guard !isCancelled else { return false }
            current = id
            exchange.waiting[id] = (arrived, nil)
            return true
        }
        guard isWanted else { return nil }
        exchange.send(.wanted(id))
        let timedOut = arrived.wait(timeout: .now() + Self.patience) == .timedOut
        let snapshot = exchange.lock.withLock {
            current = nil
            return exchange.waiting.removeValue(forKey: id)?.1
        }
        if timedOut { exchange.send(.cancelled(id)) }
        return snapshot
    }

    func cancelCapture() {
        let pending = exchange.lock.withLock {
            isCancelled = true
            return current.flatMap { id in exchange.waiting[id].map { (id, $0.0) } }
        }
        guard let (id, arrived) = pending else { return }
        arrived.signal()
        exchange.send(.cancelled(id))
    }

    /// False when nothing waits for `id` any more.
    func answer(_ id: UUID, with snapshot: ScreenSnapshot?) -> Bool {
        exchange.lock.withLock {
            guard let arrived = exchange.waiting[id]?.0 else { return false }
            exchange.waiting[id] = (arrived, snapshot)
            arrived.signal()
            return true
        }
    }
}
