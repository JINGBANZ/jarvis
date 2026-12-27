#if canImport(FoundationNetworking)
import Foundation
import FoundationNetworking
import Testing
@testable import JarvisBrainProviders

@Suite struct ByteStreamSessionTests {
    /// Which comes first is up to chance, so this takes many tries. A request that never ends stops its lane.
    @Test func aRequestCancelledWhileItOpensAlwaysEnds() async throws {
        let ended = Counter(), lanes = 4, requests = 3_000
        for _ in 0..<lanes {
            Task {
                for _ in 0..<requests {
                    let opening = Task {
                        _ = try? await ByteStreamSession.shared.open(URLRequest(url: URL(string: "http://127.0.0.1:9")!))
                    }
                    opening.cancel()
                    await opening.value
                    _ = ended.next()
                }
            }
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while ended.value < lanes * requests, .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ended.value == lanes * requests)
    }
}
#endif
