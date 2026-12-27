import Foundation

public struct ReferenceSource: Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let isDirectory: Bool

    public init(id: UUID, url: URL, isDirectory: Bool) {
        self.id = id
        self.url = url
        self.isDirectory = isDirectory
    }
}
