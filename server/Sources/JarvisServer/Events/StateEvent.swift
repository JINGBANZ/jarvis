import Foundation
import JarvisCore

struct StateEvent: ServerEvent, Equatable {
    static let type = "state"

    let status: String
    /// One sentence describing the status.
    let summary: String
    /// Whether there is something to stop.
    let running: Bool
    /// The live session. A frontend captures audio while there is one.
    let session: UUID?
    let coachingMode: String
    /// Who answers, while a session is live.
    let brain: TargetPayload?

    init(_ status: JarvisReadiness.Status, session: UUID?, mode: CoachingMode, brain: BrainTarget?) {
        self.status = switch status {
        case .checking: "checking"
        case .blocked: "blocked"
        case .recovering: "recovering"
        case .ready: "ready"
        case .cycleFailed: "cycle_failed"
        case .stopped: "stopped"
        }
        summary = status.summary
        running = status.keepsSessionActive
        self.session = session
        coachingMode = mode.rawValue
        self.brain = brain.map(TargetPayload.init)
    }
}

struct NoticeEvent: ServerEvent {
    static let type = "notice"
    let title: String
    let message: String
    /// Whether a dialog may open. Never during a live session.
    let alert: Bool
}

struct ScreenRequestEvent: ServerEvent {
    static let type = "screen_request"
    let id: UUID
}

struct ScreenCancelledEvent: ServerEvent {
    static let type = "screen_cancelled"
    let id: UUID
}
