import Foundation
import FoundationNetworking
import JarvisFakeProvider
import NIOCore
import NIOWebSocket
import Testing
@testable import JarvisSession

@Suite(.timeLimit(.minutes(1)))
struct NIOSocketTaskTests {
    @Test func messagesArriveWholeAndInOrder() async throws {
        let server = try FakeSocketServer { frame, connection in
            guard frame.opcode == .text else { return }
            let half = ByteBuffer(string: String(buffer: frame.unmaskedData))
            connection.send(WebSocketFrame(fin: false, opcode: .text, data: half))
            connection.send(WebSocketFrame(fin: true, opcode: .continuation, data: half))
        }
        defer { server.stop() }
        let long = String(repeating: "a long event ", count: 20_000)
        let socket = Socket(server)
        // Sent before the handshake finishes.
        socket.task.send(.string("one")) { _ in }
        socket.task.send(.string(long)) { _ in }
        #expect(try await socket.receive() == "oneone")
        #expect(try await socket.receive() == long + long)
    }

    @Test func aGreetingRightBehindTheUpgradeIsKept() async throws {
        let server = try FakeSocketServer(greeting: "welcome") { _, _ in }
        defer { server.stop() }
        for _ in 0..<20 {
            #expect(try await Socket(server).receive() == "welcome")
        }
    }

    @Test func aRefusedUpgradeKeepsItsStatus() async throws {
        let server = try FakeSocketServer(refusal: .unauthorized) { _, _ in }
        defer { server.stop() }
        let socket = Socket(server)
        await #expect(throws: URLError.self) { try await socket.receive() }
        #expect((socket.task.response as? HTTPURLResponse)?.statusCode == 401)
    }

    @Test func theProvidersCloseCodeComesBeforeTheFailure() async throws {
        let server = try FakeSocketServer { _, connection in connection.close(code: 4_008, reason: "quota") }
        defer { server.stop() }
        let socket = Socket(server)
        socket.task.send(.string("hello")) { _ in }
        await #expect(throws: POSIXError.self) { try await socket.receive() }
        #expect(socket.closes.value.map(\.code) == [4_008])
        #expect(socket.closes.value.map(\.reason) == ["quota"])
    }

    @Test func aCloseWaitsForTheMessagesBeforeIt() async throws {
        let server = try FakeSocketServer { _, connection in
            for number in 1...4 { connection.send("\(number)") }
            connection.close(code: 1_011, reason: "done")
        }
        defer { server.stop() }
        let socket = Socket(server)
        socket.task.send(.string("hello")) { _ in }
        for number in 1...4 {
            #expect(try await socket.receive() == "\(number)")
            try await Task.sleep(for: .milliseconds(5))
            #expect(socket.closes.value.isEmpty, "after message \(number)")
        }
        await #expect(throws: POSIXError.self) { try await socket.receive() }
        #expect(socket.closes.value.map(\.code) == [1_011])
    }

    @Test func aPingIsAnswered() async throws {
        let server = try FakeSocketServer { _, _ in }
        defer { server.stop() }
        let socket = Socket(server)
        let error = await withCheckedContinuation { done in
            socket.task.sendPing { done.resume(returning: $0) }
        }
        #expect(error == nil)
    }

    @Test func cancellingEndsEverythingWaiting() async throws {
        let server = try FakeSocketServer { _, _ in }
        defer { server.stop() }
        let socket = Socket(server)
        let message = Task { try await socket.receive() }
        try await Task.sleep(for: .milliseconds(50))
        socket.task.cancel(with: .normalClosure, reason: nil)
        await #expect(throws: URLError.self) { try await message.value }
        #expect(socket.closes.value.isEmpty)
    }

    private final class Socket: Sendable {
        final class Closes: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [(code: Int, reason: String)] = []
            var value: [(code: Int, reason: String)] { lock.withLock { stored } }
            func append(_ close: (code: Int, reason: String)) { lock.withLock { stored.append(close) } }
        }

        let closes = Closes()
        let task: NIOSocketTask

        init(_ server: FakeSocketServer) {
            let closes = closes
            task = NIOSocketTask(request: URLRequest(url: URL(string: "ws://127.0.0.1:\(server.port)/live?model=x")!)) {
                closes.append(($1.rawValue, String(decoding: $2 ?? Data(), as: UTF8.self)))
            }
            task.resume()
        }

        func receive() async throws -> String {
            let message = try await withCheckedThrowingContinuation { done in
                task.receive { done.resume(with: $0) }
            }
            guard case .string(let text) = message else { return "" }
            return text
        }
    }
}
