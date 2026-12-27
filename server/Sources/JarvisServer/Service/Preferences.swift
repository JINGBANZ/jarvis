import Foundation
import JarvisCore

/// The saved settings, read and changed as one value.
@MainActor
final class Preferences {
    let brain: BrainPreferences
    let transcription: TranscriptionPreferences
    let references: ReferencePreferences
    let coachingMode: CoachingModePreferences
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        brain = BrainPreferences(defaults: defaults)
        transcription = TranscriptionPreferences(defaults: defaults)
        references = ReferencePreferences(defaults: defaults)
        coachingMode = CoachingModePreferences(defaults: defaults)
    }

    /// Outside macOS nothing else writes them to disk.
    func save() { defaults.synchronize() }

    func payload(secrets: any SecretStore) -> SettingsPayload {
        SettingsPayload(
            route: brain.route.targets.map(TargetPayload.init),
            effort: brain.effort,
            coachingMode: coachingMode.mode,
            saveConversations: brain.saveConversations,
            transcription: transcription.payload,
            references: .init(
                enabled: !brain.disabledTools.contains(searchReferencesTool.name),
                sources: references.sources.map(\.path)),
            disabledSkills: brain.disabledSkills.sorted(),
            savedKeys: Credential.allCases.filter { secrets.apiKey(for: $0)?.isEmpty == false }.map(\.rawValue),
            needsKey: Onboarding.needsAPIKey(secrets: secrets, brain: brain, transcription: transcription))
    }

    /// Checks the whole patch before changing anything.
    func apply(_ patch: SettingsPatch) throws {
        let route = try patch.route.map { targets in
            let targets = try targets.map { try $0.target() }
            guard let first = targets.first else { throw APIError.invalid("The brain route needs at least one model.") }
            return BrainRoute(primary: first, fallbackTargets: Array(targets.dropFirst()))
        }
        let sources = try patch.references?.sources.map(references.selections)
        try patch.transcription.map(transcription.apply)

        if let route { brain.route = route }
        if let effort = patch.effort { brain.effort = effort }
        if let mode = patch.coachingMode { coachingMode.mode = mode }
        if let save = patch.saveConversations { brain.saveConversations = save }
        if let sources { references.sources = sources }
        if let enabled = patch.references?.enabled {
            if enabled {
                brain.disabledTools.remove(searchReferencesTool.name)
            } else {
                brain.disabledTools.insert(searchReferencesTool.name)
            }
        }
        if let skills = patch.disabledSkills { brain.disabledSkills = Set(skills) }
        save()
    }
}

private extension ReferencePreferences {
    /// A path that is already a source keeps its id, and with it its index.
    func selections(for paths: [String]) throws -> [ReferenceSourceSelection] {
        let known = Dictionary(sources.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        return try paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }.filter { seen.insert($0).inserted }.map { path in
            if let source = known[path] { return source }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw APIError.invalid("There is no file or folder at \(path).")
            }
            return ReferenceSourceSelection(path: path, isDirectory: isDirectory.boolValue)
        }
    }
}

private extension TranscriptionPreferences {
    var payload: SettingsPayload.Transcription {
        switch provider {
        case .openAI, .appleSpeech:
            .init(provider: provider, model: openAIModel.rawValue, languages: openAIExpectedLanguages,
                  keywords: openAIVocabularyKeywords, mode: nil)
        case .gemini:
            .init(provider: provider, model: geminiModel.rawValue, languages: geminiExpectedLanguages,
                  keywords: geminiVocabularyKeywords, mode: geminiMode)
        case .deepgram:
            .init(provider: provider, model: deepgramModel.rawValue, languages: deepgramExpectedLanguages,
                  keywords: nil, mode: nil)
        }
    }

    func apply(_ patch: SettingsPatch.Transcription) throws {
        let provider = patch.provider ?? provider
        func model<Model: RawRepresentable<String>>(_: Model.Type) throws -> Model? {
            guard let name = patch.model else { return nil }
            guard let model = Model(rawValue: name) else {
                throw APIError.invalid("\(provider.displayName) has no transcription model called “\(name)”.")
            }
            return model
        }
        switch provider {
        case .openAI:
            if let model = try model(OpenAITranscriptionModel.self) { openAIModel = model }
            if let languages = patch.languages { openAIExpectedLanguages = languages }
            if let keywords = patch.keywords { openAIVocabularyKeywords = keywords }
        case .gemini:
            if let model = try model(GeminiTranscriptionModel.self) { geminiModel = model }
            if let languages = patch.languages { geminiExpectedLanguages = languages }
            if let keywords = patch.keywords { geminiVocabularyKeywords = keywords }
            if let mode = patch.mode { geminiMode = mode }
        case .deepgram:
            if let model = try model(DeepgramTranscriptionModel.self) { deepgramModel = model }
            if let languages = patch.languages { deepgramExpectedLanguages = languages }
        case .appleSpeech:
            throw APIError.invalid("Apple Speech isn't available here.")
        }
        self.provider = provider
    }
}
