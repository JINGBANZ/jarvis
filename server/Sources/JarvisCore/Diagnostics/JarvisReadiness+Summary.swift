extension JarvisReadiness.Status {
    /// Whether there is a session, or the start of one, to stop.
    public var keepsSessionActive: Bool {
        switch self {
        case .checking, .recovering, .ready, .cycleFailed:
            true
        case .blocked, .stopped:
            false
        }
    }

    /// One sentence for a menu or a tooltip.
    public var summary: String {
        switch self {
        case .checking(let requirement):
            "Jarvis is starting — \(requirement.summary)"
        case .blocked(let blocker):
            "Jarvis is blocked — \(blocker.summary)"
        case .cycleFailed(let provider):
            "\(provider.displayName) coaching failed, still listening"
        case .recovering(.brainResponse(let provider), _):
            "\(provider.displayName) coaching attempt failed — listening continues; retrying"
        case .recovering(let requirement, let attempt):
            if let attempt {
                "Jarvis is recovering — \(requirement.summary), attempt \(attempt)"
            } else {
                "Jarvis is recovering — \(requirement.summary)"
            }
        case .ready(.full):
            "Jarvis is active"
        case .ready(.microphoneOnly):
            "Jarvis is active — microphone only"
        case .stopped:
            "Jarvis is stopped"
        }
    }
}

private extension JarvisReadiness.Requirement {
    var summary: String {
        switch self {
        case .permissions: "checking permissions"
        case .credentials: "checking credentials"
        case .brainPreparation: "preparing the brain provider"
        case .brainResponse(let provider): "waiting for \(provider.displayName)"
        case .transcriptionPreparation: "preparing transcription"
        case .transcriptionEndpoints: "connecting transcription"
        case .capture: "verifying audio capture"
        }
    }
}

private extension JarvisReadiness.Blocker {
    var summary: String {
        switch self {
        case .permissions: "permissions need attention"
        case .credentials: "credentials need attention"
        case .brain(.providerUnavailable(let failure)): failure.activitySentence
        case .transcription: "transcription needs attention"
        case .endpoint(.microphone): "microphone transcription is unavailable"
        case .endpoint(.system): "system-audio transcription is unavailable"
        case .capture(.microphone): "microphone capture is unavailable"
        case .capture(.system): "system-audio capture is unavailable"
        }
    }
}
