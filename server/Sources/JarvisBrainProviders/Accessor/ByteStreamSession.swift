#if canImport(FoundationNetworking)
import Foundation
import FoundationNetworking

/// Linux has no `URLSession.bytes(for:)`. One shared session, so requests reuse their connection.
/// `@unchecked Sendable`: `lock` guards `exchanges`, the only mutable state.
final class ByteStreamSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ByteStreamSession()

    private struct Exchange {
        var head: CheckedContinuation<HTTPURLResponse?, Error>?
        let body: AsyncThrowingStream<Data, Error>.Continuation
    }

    private let lock = NSLock()
    private var exchanges: [Int: Exchange] = [:]
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    /// Returns once the response headers arrive. Ending the stream's consumer ends the request.
    func open(_ request: URLRequest) async throws -> (AsyncThrowingStream<Data, Error>, HTTPURLResponse?) {
        let (stream, body) = AsyncThrowingStream.makeStream(of: Data.self, throwing: Error.self)
        let task = lock.withLock { session.dataTask(with: request) }
        body.onTermination = { _ in task.cancel() }
        let head = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { exchanges[task.taskIdentifier] = Exchange(head: continuation, body: body) }
                task.resume()
                // Foundation already reported a cancel that came before the line that stores the exchange.
                if Task.isCancelled { urlSession(session, task: task, didCompleteWithError: URLError(.cancelled)) }
            }
        } onCancel: {
            task.cancel()
        }
        return (stream, head)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let head = lock.withLock { () -> CheckedContinuation<HTTPURLResponse?, Error>? in
            defer { exchanges[dataTask.taskIdentifier]?.head = nil }
            return exchanges[dataTask.taskIdentifier]?.head
        }
        head?.resume(returning: response as? HTTPURLResponse)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        _ = lock.withLock { exchanges[dataTask.taskIdentifier]?.body }?.yield(data)
    }

    // The same refusal as `BrainRequestDelegate`: a followed redirect would forward the key.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Taken in one step: `open` may be storing the exchange at this very moment.
        guard let exchange = lock.withLock({ exchanges.removeValue(forKey: task.taskIdentifier) }) else { return }
        exchange.head?.resume(with: error.map { .failure($0) } ?? .success(task.response as? HTTPURLResponse))
        exchange.body.finish(throwing: error)
    }
}
#endif
