import Foundation
import JarvisCore
import JarvisSession

/// The live session's overlay: every reply and transcript becomes an event for the frontends to draw.
@MainActor
final class EventOverlay: SessionOverlay {
    private let events: EventHub
    /// The live session's replies, for a frontend that connects in the middle of it.
    private(set) var replies: [ReplyEvent] = []
    private(set) var transcript = TranscriptEvent()
    private(set) var acceptsDetail = false
    let isTranscriptPaneVisible = true

    init(events: EventHub) { self.events = events }

    func clear() { replies = [] }

    func setSessionLive(_ live: Bool) {
        acceptsDetail = live
        if !live {
            clear()
            show(TranscriptEvent())
        }
    }

    /// Every frontend learns the mode from `state`.
    func showCoachingMode(_ mode: CoachingMode, notice: String?) {}

    func showTranscript(_ content: TranscriptPaneContent) { show(TranscriptEvent(content)) }

    func showReplyProgress(_ progress: BrainReplyProgress?) {
        guard let progress else { return withdrawOpenReply() }
        guard progress.hasText else { return }
        var reply = openReply()
        reply.hint = progress.hint.trimmingCharacters(in: .whitespacesAndNewlines)
        if acceptsDetail, let markdown = progress.detailMarkdown {
            let isDrawing = ReplyDetail.endsInsideADiagram(markdown)
            // A snapshot with nothing to show yet leaves the last one standing.
            if let detail = ReplyDetail(partialMarkdown: markdown), detail.hasContent || isDrawing {
                reply.show(detail)
                if isDrawing { reply.detail = detail.deliveredMarkdown + "\n\n*Drawing diagram…*" }
            }
        }
        publish(reply)
    }

    func deliver(_ hint: String, detail: ReplyDetail?) -> ReplyDetail? {
        let hint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hint.isEmpty else {
            withdrawOpenReply()
            return nil
        }
        let shown = acceptsDetail && detail?.hasContent == true ? detail : nil
        var reply = openReply()
        reply.hint = hint
        reply.show(shown)
        reply.final = true
        publish(reply)
        return shown
    }

    nonisolated func render(_ hint: String) {
        Task { @MainActor in _ = deliver(hint, detail: nil) }
    }

    private func openReply() -> ReplyEvent {
        if let last = replies.last, !last.final { return last }
        return ReplyEvent(id: UUID(), at: Date().timeIntervalSince1970, hint: "")
    }

    private func publish(_ reply: ReplyEvent) {
        if replies.last?.id == reply.id { replies.removeLast() }
        replies.append(reply)
        events.send(reply)
    }

    private func withdrawOpenReply() {
        guard let last = replies.last, !last.final else { return }
        replies.removeLast()
        events.send(ReplyWithdrawnEvent(id: last.id))
    }

    private func show(_ transcript: TranscriptEvent) {
        guard transcript != self.transcript else { return }
        self.transcript = transcript
        events.send(transcript)
    }
}

private extension ReplyEvent {
    mutating func show(_ detail: ReplyDetail?) {
        self.detail = detail?.deliveredMarkdown
        diagram = detail?.diagram.map(DiagramPayload.init)
    }
}
