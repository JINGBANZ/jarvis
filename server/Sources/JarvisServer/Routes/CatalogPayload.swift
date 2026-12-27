import Hummingbird
import JarvisCore

/// The choices a settings window offers, with the names to show for them.
struct CatalogPayload: ResponseEncodable {
    struct Choice: Encodable { let id: String, name: String }

    struct Brain: Encodable {
        let id: BrainProvider
        let name: String
        /// Left out for a subscription, which has a sign-in instead of a key.
        let credential: String?
        let models: [Choice]
    }

    struct Transcription: Encodable {
        let id: TranscriptionProvider
        let name: String
        let models: [Choice]
        let takesKeywords: Bool
        let modes: [Choice]
    }

    struct Key: Encodable {
        let id: String
        let vendor: String
        /// What the key is for.
        let roles: String
        let placeholder: String
        /// Where to create one.
        let page: String
    }

    struct Skill: Encodable { let id: String, description: String }

    let brains: [Brain]
    let efforts: [Choice]
    let transcription: [Transcription]
    let languages: [Choice]
    let keys: [Key]
    let skills: [Skill]
}

extension CatalogPayload {
    static func current() -> CatalogPayload {
        CatalogPayload(
            brains: BrainProvider.allCases.map { provider in
                Brain(id: provider, name: provider.displayName, credential: provider.credential?.rawValue,
                      models: BrainModelCatalog.models(for: provider).map { Choice(id: $0.id, name: $0.displayName) })
            },
            efforts: ReasoningEffort.allCases.map { Choice(id: $0.rawValue, name: $0.displayName) },
            // Apple Speech has a model to download first, which the server doesn't do.
            transcription: TranscriptionProvider.allCases.filter { $0 != .appleSpeech }.map(Transcription.init),
            languages: TranscriptionLanguage.allCases.map { Choice(id: $0.rawValue, name: $0.displayName) },
            keys: Credential.allCases.map {
                Key(id: $0.rawValue, vendor: $0.vendorName, roles: $0.roles, placeholder: $0.placeholderHint,
                    page: $0.keyPageURL.absoluteString)
            },
            skills: SkillCatalog.bundled().map { Skill(id: $0.name, description: $0.description) })
    }
}

private extension CatalogPayload.Transcription {
    init(_ provider: TranscriptionProvider) {
        let models: [CatalogPayload.Choice] = switch provider {
        case .openAI: OpenAITranscriptionModel.allCases.map { .init(id: $0.rawValue, name: $0.displayName) }
        case .gemini: GeminiTranscriptionModel.allCases.map { .init(id: $0.rawValue, name: $0.displayName) }
        case .deepgram: DeepgramTranscriptionModel.allCases.map { .init(id: $0.rawValue, name: $0.displayName) }
        case .appleSpeech: []
        }
        self.init(
            id: provider, name: provider.displayName, models: models, takesKeywords: provider != .deepgram,
            modes: provider == .gemini
                ? GeminiTranscriptionMode.allCases.map { .init(id: $0.rawValue, name: $0.displayName) } : [])
    }
}
