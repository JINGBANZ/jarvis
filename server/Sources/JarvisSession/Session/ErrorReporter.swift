import JarvisCore

@MainActor
public final class ErrorReporter {
    public var onFatal: ((SessionEndReason) -> Void)?
    private let present: (UserFacingError, _ asAlert: Bool) -> Void

    public init(present: @escaping (UserFacingError, _ asAlert: Bool) -> Void) {
        self.present = present
    }

    nonisolated func report(_ error: UserFacingError,
                            context: UserFacingError.PresentationContext) {
        Task { @MainActor in self.reportImmediately(error, context: context) }
    }

    /// Synchronous, so the session stop can't run in a later task after a newer provider
    /// configuration has started.
    public func reportImmediately(_ error: UserFacingError,
                           context: UserFacingError.PresentationContext) {
        jlog("Jarvis: \(error.severity) — \(error.title): \(error.message)")
        if error.severity.stopsSession {
            onFatal?(error.sessionEndReason ?? .unexpectedError(detail: error.message))
        }
        present(error, error.severity.showsAlert(in: context))
    }
}
