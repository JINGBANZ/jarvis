#if canImport(FoundationNetworking)
import Foundation
import NIOCore
import NIOHTTP1
import NIOWebSocket

/// Sends the upgrade request, and hears about it only when the server refuses.
final class NIOSocketHandshake: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let task: NIOSocketTask
    private let head: HTTPRequestHead

    init(task: NIOSocketTask, head: HTTPRequestHead) {
        self.task = task
        self.head = head
    }

    func channelActive(context: ChannelHandlerContext) {
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .head(let head) = unwrapInboundIn(data) { task.refused(head) }
    }

    func channelInactive(context: ChannelHandlerContext) {
        task.finish(ChannelError.eof)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        task.finish(error)
        context.close(promise: nil)
    }
}

final class NIOSocketFrames: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame

    private let task: NIOSocketTask

    init(task: NIOSocketTask) {
        self.task = task
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        task.received(unwrapInboundIn(data))
    }

    func channelInactive(context: ChannelHandlerContext) {
        task.finish(ChannelError.eof)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        task.finish(error)
        context.close(promise: nil)
    }
}
#endif
