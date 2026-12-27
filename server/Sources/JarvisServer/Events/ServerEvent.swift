import Foundation
import NIOCore

/// One line of `GET /events`: the value's own fields plus its `type`.
protocol ServerEvent: Encodable, Sendable {
    static var type: String { get }
}

extension ServerEvent {
    func line() throws -> ByteBuffer {
        ByteBuffer(bytes: try JSONEncoder.wire.encode(Typed(event: self)) + Data("\n".utf8))
    }
}

private struct Typed<Event: ServerEvent>: Encodable {
    let event: Event
    private enum Key: String, CodingKey { case type }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(Event.type, forKey: .type)
        try event.encode(to: encoder)
    }
}
