import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking

// Foundation's own WebSocket sends a wrong `Connection` header on Linux and splits messages at about
// 4 KB, so `NIOSocketTask` answers the same calls there.
typealias SocketSession = NIOSocketSession
typealias SocketTask = NIOSocketTask
typealias SocketDelegate = NIOSocketDelegate
#else
typealias SocketSession = URLSession
typealias SocketTask = URLSessionWebSocketTask
typealias SocketDelegate = URLSessionWebSocketDelegate
#endif
