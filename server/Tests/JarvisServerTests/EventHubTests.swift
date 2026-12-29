import Foundation
import JarvisCore
import Testing
@testable import JarvisServer

@MainActor
@Suite struct EventHubTests {
    @Test func aFrontendGetsTheStateFirstAndThenWhatHappens() async {
        let hub = EventHub()
        var lines = hub.listen(opening: [NoticeEvent(title: "first", message: "", alert: false)]).makeAsyncIterator()
        hub.send(ReplyWithdrawnEvent(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!))

        #expect(await lines.next().map { String(buffer: $0) } == #"{"alert":false,"message":"","title":"first","type":"notice"}"# + "\n")
        #expect(await lines.next().map { String(buffer: $0) }
            == #"{"id":"11111111-2222-3333-4444-555555555555","type":"reply_withdrawn"}"# + "\n")
    }

    @Test func aFrontendThatStopsReadingIsLetGo() async {
        let hub = EventHub()
        let lines = hub.listen(opening: [])
        for _ in 0..<3_000 { hub.send(NoticeEvent(title: "", message: "", alert: false)) }

        var count = 0
        for await _ in lines { count += 1 }
        #expect(count == 2_000)
    }
}

@MainActor
@Suite struct EventOverlayTests {
    private let hub = EventHub()

    @Test func aReplyKeepsItsIdWhileItStreamsIn() {
        let overlay = EventOverlay(events: hub)
        overlay.setSessionLive(true)
        overlay.showReplyProgress(BrainReplyProgress(hint: "Use a", hintComplete: false, detailMarkdown: nil))
        let id = overlay.replies.first?.id
        _ = overlay.deliver("Use a hash map.", detail: ReplyDetail(markdown: "Because."))

        #expect(overlay.replies.map(\.id) == [id])
        #expect(overlay.replies.first?.hint == "Use a hash map.")
        #expect(overlay.replies.first?.detail == "Because.")
        #expect(overlay.replies.first?.final == true)
    }

    @Test func anAbandonedReplyGoesAway() {
        let overlay = EventOverlay(events: hub)
        overlay.setSessionLive(true)
        _ = overlay.deliver("Kept.", detail: nil)
        overlay.showReplyProgress(BrainReplyProgress(hint: "Dropped", hintComplete: false, detailMarkdown: nil))
        overlay.showReplyProgress(nil)
        #expect(overlay.replies.map(\.hint) == ["Kept."])
    }
}
