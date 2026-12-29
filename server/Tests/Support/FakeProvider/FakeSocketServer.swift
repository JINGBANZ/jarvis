import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

/// A WebSocket server on localhost standing in for a transcription provider.
public final class FakeSocketServer: Sendable {
    public typealias Answer = @Sendable (WebSocketFrame, Connection) -> Void

    public struct Connection: Sendable {
        public let id = UUID()
        public let path: String
        fileprivate let channel: any Channel

        public func send(_ text: String) {
            channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .text, data: ByteBuffer(string: text)), promise: nil)
        }

        public func send(_ frame: WebSocketFrame) {
            channel.writeAndFlush(frame, promise: nil)
        }

        public func close(code: Int, reason: String) {
            var payload = ByteBuffer()
            payload.write(webSocketErrorCode: WebSocketErrorCode(codeNumber: code))
            payload.writeString(reason)
            channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .connectionClose, data: payload), promise: nil)
        }
    }

    public let port: Int
    private let channel: any Channel

    /// `greeting` follows the upgrade in the same packet. A `refusal` answers every upgrade request
    /// with that status.
    public init(greeting: String? = nil, refusal: HTTPResponseStatus? = nil, answer: @escaping Answer) throws {
        let upgrader = NIOWebSocketServerUpgrader(
            maxFrameSize: 1 << 24,
            shouldUpgrade: { channel, _ in channel.eventLoop.makeSucceededFuture(refusal == nil ? HTTPHeaders() : nil) },
            upgradePipelineHandler: { channel, head in
                channel.eventLoop.makeCompletedFuture {
                    let connection = Connection(path: head.uri, channel: channel)
                    try channel.pipeline.syncOperations.addHandler(Frames(connection: connection, answer: answer))
                    if let greeting { connection.send(greeting) }
                }
            })
        channel = try ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let refuse = Refusal(status: refusal ?? .upgradeRequired)
                    try channel.pipeline.syncOperations.addHandler(Cork())
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(
                        withServerUpgrade: (upgraders: [upgrader], completionHandler: { context in
                            context.pipeline.removeHandler(name: "refusal", promise: nil)
                        }))
                    try channel.pipeline.syncOperations.addHandler(refuse, name: "refusal")
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        port = channel.localAddress!.port!
    }

    public func stop() { channel.close(promise: nil) }
}

/// Sends what is written close together as one packet, as a TLS record often does.
private final class Cork: ChannelOutboundHandler {
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    private var held = ByteBuffer()

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        held.writeImmutableBuffer(unwrapOutboundIn(data))
        promise?.succeed()
    }

    func flush(context: ChannelHandlerContext) {
        context.eventLoop.assumeIsolated().scheduleTask(in: .milliseconds(2)) { [self] in
            guard held.readableBytes > 0 else { return }
            context.writeAndFlush(wrapOutboundOut(held), promise: nil)
            held = ByteBuffer()
        }
    }
}

private final class Frames: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    private let connection: FakeSocketServer.Connection
    private let answer: FakeSocketServer.Answer

    init(connection: FakeSocketServer.Connection, answer: @escaping FakeSocketServer.Answer) {
        self.connection = connection
        self.answer = answer
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        if frame.opcode == .ping { connection.send(WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)) }
        answer(frame, connection)
    }
}

private final class Refusal: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    private let status: HTTPResponseStatus

    init(status: HTTPResponseStatus) { self.status = status }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .end = unwrapInboundIn(data) else { return }
        let head = HTTPResponseHead(version: .http1_1, status: status, headers: ["content-length": "0"])
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }
}
