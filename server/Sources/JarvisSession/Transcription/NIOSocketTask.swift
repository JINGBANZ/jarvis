#if canImport(FoundationNetworking)
import Foundation
import FoundationNetworking
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket

/// The part of `URLSessionWebSocketTask` that `WebSocketConnection` uses, on SwiftNIO.
///
/// `@unchecked Sendable`: `loop` confines every mutable field except `handshake`, which `lock`
/// guards. Callbacks run in order on `callbacks`, never on the event loop.
final class NIOSocketTask: @unchecked Sendable {
    typealias Message = URLSessionWebSocketTask.Message

    /// Vendors close with codes of their own, which Foundation's enum cannot hold on Linux.
    struct CloseCode: RawRepresentable, Sendable {
        let rawValue: Int
        static let normalClosure = Self(rawValue: 1000)
        static let goingAway = Self(rawValue: 1001)
    }

    static let maximumMessageBytes = 16 * 1_024 * 1_024
    private static let connectTimeout: TimeAmount = .seconds(15)
    private static let tls = Result { try NIOSSLContext(configuration: .makeClientConfiguration()) }

    private let request: URLRequest
    private let onClose: @Sendable (NIOSocketTask, CloseCode, Data?) -> Void
    private let loop = MultiThreadedEventLoopGroup.singleton.next()
    private let callbacks = DispatchQueue(label: "jarvis.provider-socket")

    private var channel: (any Channel)?
    private var isOpen = false
    private var failure: (any Error)?
    private var unsent: [(frame: WebSocketFrame, completion: @Sendable ((any Error)?) -> Void)] = []
    private var received: CircularBuffer<Message> = []
    /// A close that arrived right behind messages nobody has received yet.
    private var heldClose: WebSocketFrame?
    private var receiver: (@Sendable (Result<Message, any Error>) -> Void)?
    private var pongs: CircularBuffer<@Sendable ((any Error)?) -> Void> = []

    private let lock = NSLock()
    private var handshake: HTTPURLResponse?

    init(request: URLRequest, onClose: @escaping @Sendable (NIOSocketTask, CloseCode, Data?) -> Void) {
        self.request = request
        self.onClose = onClose
    }

    /// The answer to a refused upgrade.
    var response: URLResponse? { lock.withLock { handshake } }

    // MARK: - URLSessionWebSocketTask's calls

    func resume() {
        loop.execute { self.connect() }
    }

    /// Waits for the handshake when the socket is still opening.
    func send(_ message: Message, completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        loop.execute {
            let frame: WebSocketFrame
            switch message {
            case .string(let text): frame = Self.frame(.text, ByteBuffer(string: text))
            case .data(let data): frame = Self.frame(.binary, ByteBuffer(bytes: data))
            @unknown default: return
            }
            self.write(frame, completion: completionHandler)
        }
    }

    func receive(completionHandler: @escaping @Sendable (Result<Message, any Error>) -> Void) {
        loop.execute {
            if let message = self.received.popFirst() {
                self.callbacks.async { completionHandler(.success(message)) }
                return
            }
            if let close = self.heldClose {
                self.heldClose = nil
                self.received(close)
            }
            if let failure = self.failure {
                self.callbacks.async { completionHandler(.failure(failure)) }
            } else {
                self.receiver = completionHandler
            }
        }
    }

    func sendPing(pongReceiveHandler: @escaping @Sendable ((any Error)?) -> Void) {
        loop.execute {
            if let failure = self.failure {
                self.callbacks.async { pongReceiveHandler(failure) }
                return
            }
            self.pongs.append(pongReceiveHandler)
            self.write(Self.frame(.ping, ByteBuffer())) { _ in }
        }
    }

    func cancel(with closeCode: CloseCode, reason: Data?) {
        loop.execute {
            guard self.failure == nil else { return }
            if self.isOpen, let channel = self.channel {
                var payload = ByteBuffer()
                payload.write(webSocketErrorCode: WebSocketErrorCode(codeNumber: closeCode.rawValue))
                payload.writeBytes(reason ?? Data())
                channel.writeAndFlush(Self.frame(.connectionClose, payload))
                    .whenComplete { _ in channel.close(promise: nil) }
            } else {
                self.channel?.close(promise: nil)
            }
            self.finish(URLError(.cancelled))
        }
    }

    // MARK: - On the event loop

    private func connect() {
        guard failure == nil else { return }
        guard let url = request.url, let host = url.host(percentEncoded: false) else {
            finish(URLError(.badURL))
            return
        }
        let secure = url.scheme == "wss" || url.scheme == "https"
        ClientBootstrap(group: loop)
            .connectTimeout(Self.connectTimeout)
            .channelInitializer { [self] channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    if secure {
                        try pipeline.addHandler(NIOSSLClientHandler(
                            context: Self.tls.get(), serverHostname: host))
                    }
                    let upgrader = NIOWebSocketClientUpgrader(maxFrameSize: Self.maximumMessageBytes) { channel, _ in
                        channel.eventLoop.makeCompletedFuture { try self.upgraded(channel) }
                    }
                    // Providers send their first message right behind the upgrade.
                    try pipeline.addHTTPClientHandlers(leftOverBytesStrategy: .forwardBytes, withClientUpgrade: (
                        upgraders: [upgrader],
                        completionHandler: { $0.pipeline.removeHandler(name: "handshake", promise: nil) }))
                    try pipeline.addHandler(
                        NIOSocketHandshake(task: self, head: Self.head(of: request, host: host)), name: "handshake")
                }
            }
            .connect(host: host, port: url.port ?? (secure ? 443 : 80))
            .whenComplete { [self] result in
                switch result {
                case .success(let channel) where failure != nil: channel.close(promise: nil)
                case .success(let channel): self.channel = channel
                case .failure(let error): finish(error)
                }
            }
    }

    private static func head(of request: URLRequest, host: String) -> HTTPRequestHead {
        let parts = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true) }
        let path = parts?.percentEncodedPath ?? ""
        var headers = HTTPHeaders([("Host", parts?.port.map { "\(host):\($0)" } ?? host)])
        for (name, value) in request.allHTTPHeaderFields ?? [:] { headers.add(name: name, value: value) }
        return HTTPRequestHead(
            version: .http1_1, method: .GET,
            uri: (path.isEmpty ? "/" : path) + (parts?.percentEncodedQuery.map { "?\($0)" } ?? ""),
            headers: headers)
    }

    private func upgraded(_ channel: any Channel) throws {
        try channel.pipeline.syncOperations.addHandlers([
            NIOWebSocketFrameAggregator(
                minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 4_096,
                maxAccumulatedFrameSize: Self.maximumMessageBytes),
            NIOSocketFrames(task: self),
        ])
        self.channel = channel
        isOpen = true
        let waiting = unsent
        unsent = []
        for (frame, completion) in waiting { write(frame, completion: completion) }
    }

    func refused(_ head: HTTPResponseHead) {
        let answer = request.url.flatMap {
            HTTPURLResponse(url: $0, statusCode: Int(head.status.code), httpVersion: nil, headerFields: nil)
        }
        lock.withLock { handshake = answer }
        finish(URLError(.badServerResponse))
        channel?.close(promise: nil)
    }

    func received(_ frame: WebSocketFrame) {
        var payload = frame.unmaskedData
        switch frame.opcode {
        case .text: deliver(.string(String(buffer: payload)))
        case .binary: deliver(.data(Data(payload.readableBytesView)))
        case .ping: write(Self.frame(.pong, payload)) { _ in }
        case .pong:
            guard let handler = pongs.popFirst() else { break }
            callbacks.async { handler(nil) }
        case .connectionClose where !received.isEmpty:
            heldClose = frame
        case .connectionClose:
            let code = payload.readWebSocketErrorCode().map { CloseCode(rawValue: Int(UInt16(webSocketErrorCode: $0))) }
            let reason = Data(payload.readableBytesView)
            // Before the pending receive fails, so the close is judged by its code.
            callbacks.async { [self] in onClose(self, code ?? CloseCode(rawValue: 1005), reason) }
            finish(POSIXError(.ENOTCONN))
            channel?.writeAndFlush(Self.frame(.connectionClose, frame.unmaskedData))
                .whenComplete { [channel] _ in channel?.close(promise: nil) }
        default: break
        }
    }

    /// Only the first reason counts; closing the channel afterwards reports more.
    func finish(_ error: any Error) {
        guard failure == nil else { return }
        let failure = Self.transportError(error)
        self.failure = failure
        isOpen = false
        let (receiver, unsent, pongs) = (receiver, unsent, pongs)
        self.receiver = nil
        self.unsent = []
        self.pongs = []
        callbacks.async {
            receiver?(.failure(failure))
            for (_, completion) in unsent { completion(failure) }
            for pong in pongs { pong(failure) }
        }
    }

    private func deliver(_ message: Message) {
        guard let receiver else {
            received.append(message)
            return
        }
        self.receiver = nil
        callbacks.async { receiver(.success(message)) }
    }

    private func write(_ frame: WebSocketFrame, completion: @escaping @Sendable ((any Error)?) -> Void) {
        if let failure {
            callbacks.async { completion(failure) }
        } else if isOpen, let channel {
            channel.writeAndFlush(frame).whenComplete { [callbacks] result in
                let error: (any Error)? = if case .failure(let error) = result { Self.transportError(error) } else { nil }
                callbacks.async { completion(error) }
            }
        } else {
            unsent.append((frame, completion))
        }
    }

    private static func frame(_ opcode: WebSocketOpcode, _ payload: ByteBuffer) -> WebSocketFrame {
        WebSocketFrame(fin: true, opcode: opcode, maskKey: .random(), data: payload)
    }

    /// The errors `TransportFailureClassifier` has words for.
    private static func transportError(_ error: any Error) -> any Error {
        switch error {
        case is URLError, is POSIXError: error
        case let error as NIOConnectionError:
            URLError(error.connectionErrors.isEmpty ? .cannotFindHost : .cannotConnectToHost)
        case ChannelError.connectTimeout: URLError(.timedOut)
        case let error as IOError: POSIXError(POSIXErrorCode(rawValue: error.errnoCode) ?? .EIO)
        case is NIOSSLError, is BoringSSLError, is NIOSSLExtraError: URLError(.secureConnectionFailed)
        default: URLError(.networkConnectionLost)
        }
    }
}
#endif
