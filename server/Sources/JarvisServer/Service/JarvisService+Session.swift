import Foundation
import JarvisBrainProviders
import JarvisCore
import JarvisSession

extension JarvisService {
    /// What a Start reads from storage. An edit while it prepares makes it stale.
    private struct Inputs: Equatable {
        let transcription: TranscriptionConfiguration
        let transcriptionKey: String
        let route: BrainRoute
        let brainKeys: [Credential: String]
    }

    private var inputs: Inputs {
        let route = preferences.brain.route, transcription = preferences.transcription.configuration
        return Inputs(
            transcription: transcription,
            transcriptionKey: transcription.provider.ownCredential.flatMap { secrets.apiKey(for: $0) } ?? "",
            route: route, brainKeys: brain.savedKeys(for: route))
    }

    /// Starts, or replaces the live session, which keeps coaching until the new one is ready to take over.
    /// Progress and refusals arrive as events. A Stop, a newer Start, or an edit of what this one read
    /// discards it.
    func start() {
        let inputs = inputs, isReplacement = composition.hasAllocatedPipeline
        let context: UserFacingError.PresentationContext = isReplacement ? .runtime : .startup
        let required = Set([inputs.transcription.provider.ownCredential].compactMap { $0 })
        let configuration = JarvisReadiness.Configuration(requiredPermissions: [], requiredCredentials: required)
        sessionStart.cancel()
        let (attempt, effects) = isReplacement
            ? readiness.beginReplacement(configuration: configuration) : readiness.begin(configuration: configuration)
        composition.applyReadinessEffects(effects)

        if let failure = inputs.route.credentialFailure(available: Set(inputs.brainKeys.keys)) {
            return refuse(attempt, brain: failure, isReplacement: isReplacement)
        }
        composition.observeReadiness(
            .credentials(available: inputs.transcriptionKey.isEmpty ? [] : required), for: attempt)
        guard !inputs.transcriptionKey.isEmpty else {
            jlog("Jarvis: can't start — no transcription key.")
            if isReplacement { artifacts.sessionAudit?.record(.settingsChangeNotApplied) }
            let error = UserFacingError.noAPIKey(missing: required)
            return errorReporter.reportImmediately(isReplacement ? error.asPreflightRefusal : error, context: context)
        }

        references.reconcile()
        let admission = PendingReferenceAdmission(library: references.library, deadline: .now + .seconds(2))
        sessionStart.prepare(attempt, references: admission) { [weak self] in
            guard let self else { return }
            let proxy = await brain.proxyReadiness(for: inputs.route, preparingStart: true)
            guard sessionStart.isCurrent(attempt) else { return }
            guard proxy != .superseded, inputs == self.inputs, let references = try? await admission.result() else {
                guard sessionStart.isCurrent(attempt) else { return }
                sessionStart.cancel()
                return discard(attempt)
            }
            guard sessionStart.finish(attempt) else { return }
            guard inputs == self.inputs else {
                admission.cancel()
                return discard(attempt)
            }
            if let proxy { signIns.record(proxy) }
            install(attempt, inputs, references, proxy: proxy, isReplacement: isReplacement, context: context)
        }
    }

    private func install(
        _ attempt: JarvisReadiness.Session, _ inputs: Inputs, _ references: ReferenceAdmissionResult,
        proxy: LocalProxySupervisor.Readiness?, isReplacement: Bool, context: UserFacingError.PresentationContext
    ) {
        guard readiness.isCurrent(attempt) else { return }
        let availability = brain.availability(for: inputs.route, proxy: proxy, keys: inputs.brainKeys)
        if let failure = availability.blockingFailure {
            return refuse(attempt, brain: failure, isReplacement: isReplacement)
        }
        // Commit before teardown so the outgoing session's late callbacks carry a retired token.
        composition.applyReadinessEffects(readiness.commitReplacement(attempt))
        stop(reason: .replacedByNewSession, preserving: attempt)
        activeTarget = availability.failure(for: inputs.route.primary) == nil ? inputs.route.primary : nil
        let started = composition.start(
            SessionComposition.Inputs(
                transcription: inputs.transcription, transcriptionKey: inputs.transcriptionKey,
                brainKeys: inputs.brainKeys, brainRoute: inputs.route,
                saveConversations: preferences.brain.saveConversations, appleSpeechLocale: nil,
                // Which screen to capture is the frontend's business.
                screen: ScreenCaptureSelection(scope: .activeWindow, explicitDisplay: nil, browserTextEnabled: false),
                references: references, coachingMode: preferences.coachingMode.mode),
            proxy: proxy, readinessSession: attempt, reportContext: context)
        sessionDidChange(live: started)
    }

    private func refuse(_ attempt: JarvisReadiness.Session, brain failure: ProviderFailure, isReplacement: Bool) {
        jlog("Jarvis: can't start — no target in the route can coach: \(failure.activitySentence)")
        if isReplacement { artifacts.sessionAudit?.record(.settingsChangeNotApplied) }
        composition.observeReadiness(.brainPreparation(.blocked(.providerUnavailable(failure))), for: attempt)
    }

    private func discard(_ attempt: JarvisReadiness.Session) {
        guard readiness.isCurrent(attempt) else { return }
        composition.applyReadinessEffects(readiness.stop(session: attempt))
    }

    /// Safe to call when already stopped.
    func stop(reason: SessionEndReason, preserving kept: JarvisReadiness.Session? = nil) {
        sessionStart.cancel()
        // A blocker from before the session existed stays visible until the next Start.
        let keepsBlocker = !composition.hasAllocatedPipeline && reason != .applicationQuit && readiness.status.isBlocked
        composition.stop(reason: reason)
        activeTarget = nil
        if !keepsBlocker, let current = readiness.activeSession, current != kept {
            composition.applyReadinessEffects(readiness.stop(session: current))
        }
        // A replacement hands over without a moment in which frontends would stop capturing.
        if kept == nil { sessionDidChange(live: false) }
    }

    func cancelStart(using provider: BrainProvider) {
        guard preferences.brain.route.targets.contains(where: { $0.provider == provider }),
              let attempt = sessionStart.cancel() else { return }
        discard(attempt)
    }
}

private extension JarvisReadiness.Status {
    var isBlocked: Bool {
        if case .blocked = self { true } else { false }
    }
}
