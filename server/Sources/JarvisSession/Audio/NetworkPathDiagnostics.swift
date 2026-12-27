#if canImport(Network)
import Foundation
import JarvisCore
import Network

// @unchecked: `summary` is the only cross-queue mutable state and every access is guarded by
// `lock`. `NWPathMonitor` calls back on `queue`, which actor isolation cannot express.
public final class NetworkPathDiagnostics: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "jarvis.network-path")
    private let lock = NSLock()
    private var summary = "not observed yet"

    public init() {}

    public var currentSummary: String {
        lock.lock(); defer { lock.unlock() }
        return summary
    }

    public func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let next = Self.describe(path)
            self.lock.lock()
            let changed = next != self.summary
            self.summary = next
            self.lock.unlock()
            if changed { jlog("Jarvis network path: \(next)") }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }

    private static func describe(_ path: NWPath) -> String {
        let status: String = switch path.status {
        case .satisfied: "satisfied"
        case .requiresConnection: "requires connection"
        case .unsatisfied: "unsatisfied"
        @unknown default: "unknown"
        }
        let interfaces = [
            (NWInterface.InterfaceType.wifi, "wifi"),
            (.wiredEthernet, "ethernet"),
            (.cellular, "cellular"),
            (.loopback, "loopback"),
            (.other, "other"),
        ].compactMap { path.usesInterfaceType($0.0) ? $0.1 : nil }
        let route = interfaces.isEmpty ? "no active interface" : interfaces.joined(separator: "+")
        return "\(status), \(route), expensive=\(path.isExpensive), constrained=\(path.isConstrained)"
    }
}
#else
public final class NetworkPathDiagnostics: Sendable {
    public let currentSummary = "unavailable"
    public init() {}
    public func start() {}
}
#endif
