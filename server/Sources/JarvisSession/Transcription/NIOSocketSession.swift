#if canImport(FoundationNetworking)
import Foundation
import FoundationNetworking

protocol NIOSocketDelegate: AnyObject, Sendable {
    func urlSession(
        _ session: NIOSocketSession, webSocketTask: NIOSocketTask,
        didCloseWith closeCode: NIOSocketTask.CloseCode, reason: Data?)
}

/// The part of `URLSession` that owns one `NIOSocketTask`.
///
/// `@unchecked Sendable`: `lock` guards `task`; `delegate` is a weak reference set once.
final class NIOSocketSession: @unchecked Sendable {
    private weak var delegate: (any NIOSocketDelegate)?
    private let lock = NSLock()
    private weak var task: NIOSocketTask?

    init(configuration: URLSessionConfiguration, delegate: any NIOSocketDelegate, delegateQueue: OperationQueue?) {
        self.delegate = delegate
    }

    func webSocketTask(with request: URLRequest) -> NIOSocketTask {
        let task = NIOSocketTask(request: request) { [weak self] task, code, reason in
            guard let self else { return }
            self.delegate?.urlSession(self, webSocketTask: task, didCloseWith: code, reason: reason)
        }
        lock.withLock { self.task = task }
        return task
    }

    func invalidateAndCancel() {
        lock.withLock { task }?.cancel(with: .goingAway, reason: nil)
    }
}
#endif
