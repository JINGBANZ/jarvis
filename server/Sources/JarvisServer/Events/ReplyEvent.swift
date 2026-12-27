import Foundation
import JarvisCore

struct ReplyEvent: ServerEvent {
    static let type = "reply"

    let id: UUID
    /// When its first text arrived, Unix time.
    let at: TimeInterval
    var hint: String
    /// Markdown.
    var detail: String?
    var diagram: DiagramPayload?
    var final = false
}

struct ReplyWithdrawnEvent: ServerEvent {
    static let type = "reply_withdrawn"
    let id: UUID
}

/// The detail's `mermaid` block, already checked and parsed, so no frontend parses a model's text.
struct DiagramPayload: Encodable, Sendable {
    struct Node: Encodable { let id: String, label: String }
    struct Edge: Encodable {
        let from: String, to: String
        let label: String?
        let dashed: Bool
        let color: String?
        let width: Double
    }

    let direction: String
    let nodes: [Node]
    let edges: [Edge]

    init(_ diagram: DiagramHint) {
        direction = switch diagram.direction {
        case .leftToRight: "right"
        case .topDown: "down"
        }
        nodes = diagram.nodes.map { Node(id: $0.id, label: $0.label) }
        edges = diagram.edges.map {
            Edge(from: $0.from, to: $0.to, label: $0.label, dashed: $0.dashed,
                 color: $0.stroke.map { String(format: "#%06x", $0) }, width: $0.strokeWidth)
        }
    }
}
