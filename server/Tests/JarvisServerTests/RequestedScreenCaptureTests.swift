import Foundation
import JarvisCore
import Synchronization
import Testing
@testable import JarvisServer

@Suite struct RequestedScreenCaptureTests {
    private static let selection = ScreenCaptureSelection(
        scope: .activeWindow, explicitDisplay: nil, browserTextEnabled: false)

    /// Captures on a thread of its own, as coaching does, and lets the test answer the request.
    private func capture(
        answering: @escaping @Sendable (RequestedScreenCapture, any ScreenCapturing, UUID) -> Void
    ) async -> (snapshot: ScreenSnapshot?, cancelled: Int) {
        let (requests, sent) = AsyncStream.makeStream(of: RequestedScreenCapture.Request.self)
        let cancelled = Mutex(0)
        let screen = RequestedScreenCapture { request in
            if case .cancelled = request { cancelled.withLock { $0 += 1 } }
            sent.yield(request)
        }
        let attempt = screen.makeAttemptCapture()
        let snapshot = Task.detached {
            await withCheckedContinuation { (done: CheckedContinuation<ScreenSnapshot?, Never>) in
                Thread.detachNewThread { done.resume(returning: attempt.capture(Self.selection)) }
            }
        }
        for await case .wanted(let id) in requests {
            answering(screen, attempt, id)
            break
        }
        return (await snapshot.value, cancelled.withLock { $0 })
    }

    @Test func aPictureReachesTheAttemptThatAsked() async {
        let answer = ScreenSnapshot(imageBase64: "/9j/")
        let result = await capture { screen, _, id in
            #expect(!screen.answer(UUID(), with: answer), "nobody asked for that one")
            #expect(screen.answer(id, with: answer))
        }
        #expect(result.snapshot == answer)
        #expect(result.cancelled == 0)
    }

    @Test func aFrontendWithoutAPictureEndsTheWait() async {
        let result = await capture { screen, _, id in #expect(screen.answer(id, with: nil)) }
        #expect(result.snapshot == nil)
    }

    @Test func aCancelledAttemptStopsWaitingAndTellsTheFrontend() async {
        let result = await capture { _, attempt, _ in attempt.cancelCapture() }
        #expect(result.snapshot == nil)
        #expect(result.cancelled == 1)
    }
}
