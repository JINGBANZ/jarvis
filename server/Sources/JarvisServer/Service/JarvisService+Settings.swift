import Foundation
import JarvisCore
import JarvisSession

extension JarvisService {
    /// Brain and coaching-mode changes reach a live session at once; the rest waits for the next Start.
    func change(_ patch: SettingsPatch) throws -> SettingsPayload {
        let before = settings
        try preferences.apply(patch)
        if patch.references != nil { configureReferences() }
        if patch.route != nil || patch.effort != nil {
            Task { await brain.applyBrainPreferencesToRunningSession(update: patch.route == nil ? .effortEdit : .topologyEdit) }
        }
        if let mode = patch.coachingMode, mode != before.coachingMode {
            composition.applyCoachingMode(mode, notice: "")
            publishState()
        }
        return publishSettings()
    }

    func save(key: String, for credential: Credential) throws {
        let key = try checked(key)
        guard secretFile.setApiKey(key, for: credential) else {
            throw APIError(status: .internalServerError, code: "not_saved", message: "Couldn't save the key.")
        }
        composition.applySavedAPIKey(key, for: credential)
        publishSettings()
    }

    /// Checks the saved key when none is given.
    func check(key: String?, for credential: Credential) async throws -> KeyVerdict {
        guard let key = try key.map(checked) ?? secrets.apiKey(for: credential) else {
            throw APIError.invalid("Enter a key first.")
        }
        let verdict = await CredentialVerifier().check(credential, key: key)
        return KeyVerdict(verdict, for: credential)
    }

    func adopt(_ credential: Credential) {
        Onboarding.adopt(credential, brain: preferences.brain, transcription: preferences.transcription)
        preferences.save()
        publishSettings()
    }

    @discardableResult
    private func publishSettings() -> SettingsPayload {
        let settings = settings
        events.send(settings)
        return settings
    }

    /// A key ends up in a request header, where a line break would start another one.
    private func checked(_ key: String) throws -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw APIError.invalid("Enter a key first.") }
        guard key.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
            throw APIError.invalid("That doesn't look like a key: it contains spaces or special characters.")
        }
        return key
    }
}
