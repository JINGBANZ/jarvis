import JarvisCore

/// What a live session shows on screen, beyond the replies themselves.
@MainActor
public protocol SessionOverlay: OverlayRendering {
    var isTranscriptPaneVisible: Bool { get }
    func clear()
    func setSessionLive(_ live: Bool)
    func showCoachingMode(_ mode: CoachingMode, notice: String?)
    func showTranscript(_ content: TranscriptPaneContent)
}
