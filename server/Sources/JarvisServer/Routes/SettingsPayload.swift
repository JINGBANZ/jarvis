import Hummingbird
import JarvisCore

/// Every saved setting a frontend may show, in the shape `SettingsPatch` changes it.
struct SettingsPayload: ServerEvent, ResponseEncodable {
    static let type = "settings"

    struct Transcription: Encodable {
        let provider: TranscriptionProvider
        let model: String
        /// Empty means automatic detection.
        let languages: [TranscriptionLanguage]
        /// Left out when the provider takes none.
        let keywords: [String]?
        let mode: GeminiTranscriptionMode?
    }

    struct References: Encodable {
        let enabled: Bool
        let sources: [String]
    }

    /// The first one coaches; the rest take over in order when it fails.
    let route: [TargetPayload]
    let effort: ReasoningEffort
    let coachingMode: CoachingMode
    let saveConversations: Bool
    let transcription: Transcription
    let references: References
    let disabledSkills: [String]
    let savedKeys: [String]
    /// Whether a key is still missing before Jarvis can start.
    let needsKey: Bool
}

/// Fields left out stay as they are.
struct SettingsPatch: Decodable {
    struct Transcription: Decodable {
        let provider: TranscriptionProvider?
        /// This and the rest belong to `provider`, or to the current one without it.
        let model: String?
        let languages: [TranscriptionLanguage]?
        let keywords: [String]?
        let mode: GeminiTranscriptionMode?
    }

    struct References: Decodable {
        let enabled: Bool?
        let sources: [String]?
    }

    let route: [TargetPayload]?
    let effort: ReasoningEffort?
    let coachingMode: CoachingMode?
    let saveConversations: Bool?
    let transcription: Transcription?
    let references: References?
    let disabledSkills: [String]?
}
