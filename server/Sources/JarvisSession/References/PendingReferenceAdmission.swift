import Foundation
import JarvisCore

@MainActor
public final class PendingReferenceAdmission {
    public let startID: UUID
    private let library: ReferenceLibrary
    private let task: Task<ReferenceAdmissionResult, Error>

    public init(library: ReferenceLibrary, deadline: ContinuousClock.Instant, startID: UUID = UUID()) {
        self.startID = startID
        self.library = library
        task = Task { try await library.admit(startID: startID, deadline: deadline) }
    }

    public func result() async throws -> ReferenceAdmissionResult { try await task.value }

    public func cancel() {
        task.cancel()
        library.abandon(startID: startID)
    }
}
