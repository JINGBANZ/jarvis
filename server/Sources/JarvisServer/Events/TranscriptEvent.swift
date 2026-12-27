import JarvisCore

struct TranscriptEvent: ServerEvent, Equatable {
    static let type = "transcript"

    struct Row: Encodable, Equatable {
        let speaker: String, text: String, state: String
    }

    var rows: [Row] = []
}

extension TranscriptEvent {
    init(_ content: TranscriptPaneContent) {
        rows = content.rows.map { row in
            let state = switch row.state {
            case .handled: "handled"
            case .unhandled: "unhandled"
            case .inProgress: "in_progress"
            }
            return Row(speaker: row.speaker.rawValue, text: row.text, state: state)
        }
    }
}
