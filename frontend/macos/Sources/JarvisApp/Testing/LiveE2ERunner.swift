#if JARVIS_LIVE_E2E // Debug builds only: see liveE2ESettings in Package.swift
import JarvisScenarioHarness
import AppKit
import JarvisBrainProviders
import JarvisCore
import JarvisOverlay
import JarvisSession

// Design: wiki/live-e2e-tests.md
@MainActor
final class LiveE2ERunner: BrainCompositionHost {
    enum Failure: Error, CustomStringConvertible {
        case credentialUnavailable
        case defaultsSuiteUnavailable
        case notReadyToStart(String)
        case startFailed
        case noFixtureAudio(Int)
        case unexpectedSessionEnd(String)
        case timedOut(String)
        case compactionNotAccepted
        case aborted

        var description: String {
            switch self {
            case .credentialUnavailable:
                "OpenAI API key unavailable in the owner-only key file or OPENAI_API_KEY"
            case .defaultsSuiteUnavailable: "Could not open the live e2e defaults suite"
            case .notReadyToStart(let blocker): "Start is blocked: \(blocker)"
            case .startFailed: "The session composition could not start"
            case .noFixtureAudio(let step): "Step \(step) speaks, but this scenario has no fixture audio"
            case .unexpectedSessionEnd(let reason): "The session ended unexpectedly: \(reason)"
            case .timedOut(let what): "Timed out waiting for \(what)"
            case .compactionNotAccepted: "The first history compaction did not accept a summary"
            case .aborted: "Live e2e scenario aborted"
            }
        }
    }

    private enum AttemptEvent {
        case started(CoachingAttemptAuditEvent.Started)
        case finished(id: Int)
    }

    private struct SpokenStepMark {
        let eventIndex: Int
        let transcriptBoundary: Int
    }

    private struct SpokenClips {
        let line: [Int16]
        let overlap: [Int16]?
    }

    private static let defaultsSuite = "com.jarvis.coach.dev.live-e2e"
    /// Seven responses at the 15 s live-coaching timeout is 105 s of provider time alone.
    private static let attemptTimeout: TimeInterval = 240
    private static let stepTimeout: TimeInterval = 60
    private static let scenarioTimeout: TimeInterval = 20 * 60
    private static let settleDuration: Duration = .milliseconds(1_500)

    private let options: LiveE2EOptions
    private let secrets: any SecretStore
    private let readiness = JarvisReadiness()
    private let errorReporter = ErrorReporter()
    private let artifacts: SessionArtifacts
    private let speech: FixtureSpeech
    private let screen = FixtureScreenCapture()
    private var brain: BrainComposition!
    private var composition: SessionComposition!
    private let references: ReferenceRuntime
    private var pendingReferenceAdmission: PendingReferenceAdmission?
    private var fixtureSource: FixtureAudioSource?
    /// Uses the developer's own sign-ins, not the run-local secrets directory.
    private let supervisor = LocalProxySupervisor(
        executable: LocalProxySupervisor.bundledExecutable(),
        home: FileSecretStore().directoryURL.appendingPathComponent("proxy", isDirectory: true),
        launcher: AppProcessComposition.makeLauncher())
    private var prepSources: [ReferenceSourceSelection] = []
    private var sessionEnd: SessionEndReason?
    private var expectsSessionEnd = false
    private var drain: Task<Void, Never>?
    private var attemptEvents: [AttemptEvent] = []
    private var earlyClipMarks: [Int: SpokenStepMark] = [:]
    private var stepAttemptLines: [String] = []
    private var currentStep: Int?
    private var runDeadline = Date.distantFuture

    init(options: LiveE2EOptions) {
        self.options = options
        references = ReferenceRuntime(home: options.outputDirectory.appendingPathComponent("references", isDirectory: true),
            launcher: AppProcessComposition.makeLauncher())
        // A run-local secrets directory lets a scenario supply an invalid key.
        secrets = ChainedSecretStore([
            FileSecretStore(directoryURL: options.secretsDirectory), EnvSecretStore(),
        ])
        artifacts = SessionArtifacts(
            baseDirectory: options.outputDirectory.appendingPathComponent("session", isDirectory: true))
        speech = FixtureSpeech(
            directory: options.outputDirectory.appendingPathComponent("fixtures", isDirectory: true),
            launcher: AppProcessComposition.makeLauncher())
    }

    /// Writes `live-e2e-finished` only after the session evidence is sealed.
    func run() async {
        await withTaskCancellationHandler {
            await runBody()
        } onCancel: {
            Task { @MainActor in self.pendingReferenceAdmission?.cancel() }
        }
    }

    private func runBody() async {
        runDeadline = Date().addingTimeInterval(Self.scenarioTimeout)
        do {
            try await runScenario()
            try removeGeneratedAudio()
            try TranscriptionBenchmarkFiles.createMarker(
                named: "live-e2e-finished", in: options.outputDirectory)
        } catch {
            jlog("Jarvis live e2e failed: \(error)")
            if let composition, sessionEnd == nil {
                drain = composition.stop(reason: .stoppedByUser)
            }
            await drain?.value
            var failure = String(describing: error)
            do {
                try removeGeneratedAudio()
            } catch {
                failure += "; removing synthesized speech also failed: \(error)"
            }
            writeFailure(failure)
        }
        await references.stop()
    }

    func removeGeneratedAudio() throws {
        try speech.removeDirectory()
    }

    func stopOwnedHelpers() async {
        pendingReferenceAdmission?.cancel()
        if let composition, sessionEnd == nil { drain = composition.stop(reason: .applicationQuit) }
        supervisor.terminateNow()
        await references.stop()
    }

    // MARK: - Scenario

    private func runScenario() async throws {
        let scenario = try LiveE2EScenario.load(
            from: options.scenarioURL, fixturesDirectory: options.fixturesDirectory)
        try speech.prepareDirectory()
        let clips = try synthesizeLines(of: scenario)
        try removeGeneratedAudio()
        let preferences = try makePreferences(for: scenario)
        var send: BrainAccessor.Sender?
        if scenario.id == LiveE2ECacheCheck.scenarioID {
            runDeadline = Date().addingTimeInterval(LiveE2ECacheBudget.maximumDuration)
            preferences.effort = .low
            send = LiveE2ECacheTransport.sender(
                provider: scenario.brain.primary,
                budget: LiveE2ECacheBudget(provider: scenario.brain.primary), supervisor: supervisor)
        }
        brain = BrainComposition(
            secrets: secrets, host: self, supervisor: supervisor,
            preferences: preferences, send: send)
        prepSources = scenario.prepNotes.map {
            [ReferenceSourceSelection(
                path: options.fixturesDirectory.appendingPathComponent($0).path,
                isDirectory: false)]
        } ?? []
        references.configure(enabled: !preferences.disabledTools.contains(searchReferencesTool.name), sources: prepSources, disabledTools: preferences.disabledTools)
        composition = makeComposition(for: scenario)

        let steps = scenario.steps
        var index = 0
        try await startSession(scenario)
        guard !expectsSessionEnd else { return }

        while index < steps.count {
            currentStep = index
            try checkAbort()
            switch steps[index] {
            case .screen(let fixture):
                screen.show(try Data(contentsOf: options.fixturesDirectory.appendingPathComponent(fixture)))
            case .press(let shortcut):
                let mark = attemptEvents.count
                composition.requestShortcut(shortcut)
                try await awaitAttempt(step: index, since: mark, onStart: nil,
                                       matching: .shortcut(shortcut))
            case .say(let line, let overlap, _):
                guard fixtureSource != nil, let spoken = clips[index] else {
                    throw Failure.noFixtureAudio(index)
                }
                let mark: SpokenStepMark
                if let early = earlyClipMarks[index] {
                    mark = early
                } else {
                    mark = spokenStepMark()
                    play(spoken, line: line, overlap: overlap)
                }
                // A next line marked `whileAttemptRunning` plays once this attempt starts.
                var onStart: (() -> Void)?
                let next = index + 1
                if next < steps.count, case .say(let nextLine, let nextOverlap, true) = steps[next],
                   let nextClips = clips[next] {
                    onStart = { [weak self] in
                        guard let self else { return }
                        self.earlyClipMarks[next] = self.spokenStepMark()
                        self.play(nextClips, line: nextLine, overlap: nextOverlap)
                    }
                }
                try await awaitAttempt(step: index, since: mark.eventIndex, onStart: onStart,
                                       matching: .speech(speaker: line.speaker,
                                                         transcriptBoundary: mark.transcriptBoundary))
            case .switchBrain(let provider):
                brain.preferences.route = BrainRoute(
                    primary: LiveE2EScenario.target(for: provider), fallbackTargets: [])
                await brain.applyBrainPreferencesToRunningSession(
                    update: .topologyEdit)
            case .waitForCompaction:
                try await awaitCompaction()
            case .stop:
                drain = composition.stop(reason: .stoppedByUser)
                await drain?.value
            }
            index += 1
        }
    }

    private func startSession(_ scenario: LiveE2EScenario) async throws {
        let credential = scenario.transcription.target.provider.ownCredential
        let key = credential.flatMap { secrets.apiKey(for: $0) } ?? ""
        guard credential == nil || !key.isEmpty else { throw Failure.credentialUnavailable }
        let route = brain.preferences.route
        let saveConversations = brain.preferences.saveConversations
        // No system-audio probe: fixtures never open the tap, and the device scenario fails at
        // capture start when that grant is gone.
        let begun = readiness.begin(configuration: JarvisReadiness.Configuration(
            requiredPermissions: Set(JarvisReadiness.Permission.allCases).subtracting([.systemAudio]),
            requiredCredentials: Set([credential].compactMap { $0 })))
        let readinessSession = begun.session
        composition.applyReadinessEffects(begun.effects)
        composition.observeReadiness(
            .permissions(granted: Permissions.grantedReadinessPermissions()), for: readinessSession)
        composition.observeReadiness(
            .credentials(available: Set(Credential.allCases.filter {
                secrets.apiKey(for: $0)?.isEmpty == false
            })),
            for: readinessSession)
        if case .blocked(let blocker) = readiness.status {
            throw Failure.notReadyToStart(String(describing: blocker))
        }
        let referenceStartID = UUID()
        let referenceDeadline = ContinuousClock.now + .seconds(2)
        references.reconcile()
        let referenceTask = PendingReferenceAdmission(library: references.library, deadline: referenceDeadline, startID: referenceStartID)
        pendingReferenceAdmission = referenceTask
        defer {
            referenceTask.cancel()
            references.library.abandon(startID: referenceStartID)
            if pendingReferenceAdmission === referenceTask { pendingReferenceAdmission = nil }
        }
        let proxy = await brain.proxyReadiness(for: route, preparingStart: true)
        if let failure = brain.availability(for: route, proxy: proxy, keys: brain.savedKeys(for: route)).blockingFailure {
            throw Failure.notReadyToStart(failure.activitySentence)
        }

        expectsSessionEnd = scenario.audio == .fixtureNoMicrophone
            || scenario.transcription.key == .invalid
        let appleLocale: Locale?
        if case .appleSpeech(let locale) = scenario.transcription.target {
            if #available(macOS 26.0, *) {
                appleLocale = try await AppleSpeechModelPreparation.prepare(localeIdentifier: locale)
            } else {
                throw Failure.notReadyToStart("Apple Speech requires macOS 26")
            }
        } else {
            appleLocale = nil
        }
        let referenceAdmission = try await referenceTask.result()
        try Task.checkCancellation()
        let inputs = SessionComposition.Inputs(
            transcription: scenario.transcription.target.configuration(
                expectedLanguages: scenario.transcription.expectedLanguages),
            transcriptionKey: key,
            brainKeys: brain.savedKeys(for: route),
            brainRoute: route,
            saveConversations: saveConversations,
            appleSpeechLocale: appleLocale,
            screen: SessionPlan.default.screen,
            references: referenceAdmission,
            coachingMode: .automatic)
        guard composition.start(
            inputs, proxy: proxy, readinessSession: readinessSession,
            reportContext: .runtime)
        else { throw Failure.startFailed }

        let limit = Date().addingTimeInterval(Self.stepTimeout)
        if expectsSessionEnd {
            try await wait(until: limit, for: "the session to end") { self.sessionEnd != nil }
            await drain?.value
        } else {
            let mode: JarvisReadiness.ReadyMode =
                scenario.audio == .fixtureNoSystem ? .microphoneOnly : .full
            try await wait(until: limit, for: "coaching ready") {
                self.readiness.status == .ready(mode)
            }
        }
    }

    private func makeComposition(for scenario: LiveE2EScenario) -> SessionComposition {
        let box = OverlayComposition.makeBox()
        let audio = scenario.audio
        let isCache = scenario.id == LiveE2ECacheCheck.scenarioID
        var config = isCache ? LiveE2ECacheFixture.config : .default
        if !isCache, let threshold = scenario.historyCompactionTokenThreshold {
            config.historyCompactionTokenThreshold = threshold
        }

        let (events, continuation) = AsyncStream.makeStream(of: CoachingAttemptAuditEvent.self)
        Task { @MainActor [weak self] in
            for await event in events {
                self?.note(event)
            }
        }
        let composition = SessionComposition(
            brain: brain,
            referenceLibrary: references.library,
            artifacts: artifacts,
            overlayBox: box,
            readiness: readiness,
            errorReporter: errorReporter,
            config: config,
            loadSkills: { isCache ? [LiveE2ECacheFixture.skill] : SkillCatalog.bundled() },
            makeAttemptAuditing: { evidence in
                LiveE2EAttemptObserver(evidence: evidence, observe: { continuation.yield($0) })
            },
            makeScreenCapture: { [screen] _ in screen },
            makeAudioSource: { [weak self] audioFormat, silenceDuration, delivery in
                let liveStreams: Set<AudioTimeline.Stream>
                switch audio {
                case .device:
                    return AggregateEchoCapture(
                        audioFormat: audioFormat,
                        localTurnDetectionSilenceDuration: silenceDuration,
                        delivery: delivery)
                case .fixture: liveStreams = [.microphone, .system]
                case .fixtureNoSystem: liveStreams = [.microphone]
                case .fixtureNoMicrophone: liveStreams = [.system]
                }
                let source = FixtureAudioSource(
                    liveStreams: liveStreams, audioFormat: audioFormat, delivery: delivery)
                self?.fixtureSource = source
                return source
            })
        // Stop so the evidence seals. Runtime context only, so no alert can block this process.
        errorReporter.onFatal = { [weak self] reason in
            guard let self else { return }
            self.sessionEnd = reason
            self.drain = self.composition.stop(reason: reason)
        }
        return composition
    }

    private func makePreferences(for scenario: LiveE2EScenario) throws -> BrainPreferences {
        // Cleared private suite, so the developer's own settings are never read or written.
        // It never holds a secret.
        guard let defaults = UserDefaults(suiteName: Self.defaultsSuite) else {
            throw Failure.defaultsSuiteUnavailable
        }
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        let preferences = BrainPreferences(defaults: defaults)
        preferences.route = BrainRoute(
            primary: LiveE2EScenario.target(for: scenario.brain.primary, modelID: scenario.brain.model),
            fallbackTargets: scenario.brain.fallbacks.map { LiveE2EScenario.target(for: $0) })
        preferences.disabledTools = Set(scenario.capabilities.disabledTools)
        preferences.disabledSkills = Set(scenario.capabilities.disabledSkills)
        return preferences
    }

    private func synthesizeLines(of scenario: LiveE2EScenario) throws -> [Int: SpokenClips] {
        func voice(for speaker: Speaker) -> String {
            speaker == .me ? scenario.voices.me : scenario.voices.them
        }
        var clips: [Int: SpokenClips] = [:]
        for (index, step) in scenario.steps.enumerated() {
            guard case .say(let line, let overlap, _) = step else { continue }
            clips[index] = SpokenClips(
                line: try speech.samples(for: line.text, voice: voice(for: line.speaker),
                    sampleRate: scenario.transcription.target.provider.audioFormat.sampleRate),
                overlap: try overlap.map {
                    try speech.samples(for: $0.text, voice: voice(for: $0.speaker),
                        sampleRate: scenario.transcription.target.provider.audioFormat.sampleRate)
                })
        }
        return clips
    }

    private func play(
        _ clips: SpokenClips, line: LiveE2EScenario.Line, overlap: LiveE2EScenario.Overlap?
    ) {
        fixtureSource?.schedule(clips.line, on: Self.stream(for: line.speaker))
        if let overlap, let overlapSamples = clips.overlap {
            fixtureSource?.schedule(
                overlapSamples, on: Self.stream(for: overlap.speaker),
                afterSeconds: overlap.afterSeconds)
        }
    }

    // MARK: - Waits

    private func spokenStepMark() -> SpokenStepMark {
        SpokenStepMark(eventIndex: attemptEvents.count,
                       transcriptBoundary: composition.liveE2ETranscriptBoundary)
    }

    private func awaitCompaction() async throws {
        var outcome: String?
        try await wait(until: Date().addingTimeInterval(BrainWorkloadTimeout.historyCompaction + 5),
                       for: "first history compaction") {
            guard let directory = self.artifacts.currentSessionDir,
                  let log = try? String(contentsOf: directory.appendingPathComponent("jarvis-debug.log"),
                                        encoding: .utf8) else { return false }
            outcome = log.split(separator: "\n").map(String.init).first {
                $0.contains("History compaction:") && !$0.contains("History compaction: started")
            }
            return outcome != nil
        }
        guard outcome?.contains("History compaction: accepted") == true else {
            throw Failure.compactionNotAccepted
        }
    }

    private func awaitAttempt(
        step: Int,
        since mark: Int,
        onStart: (() -> Void)?,
        matching: LiveE2EAttemptMatch
    ) async throws {
        let limit = Date().addingTimeInterval(Self.attemptTimeout)
        var matched: Int?
        try await wait(until: limit, for: "step \(step)'s coaching attempt to start") {
            matched = self.firstStartedAttempt(since: mark, matching: matching)
            return matched != nil
        }
        guard let attemptID = matched else { return }
        onStart?()
        try await wait(until: limit, for: "attempt \(attemptID) to finish") {
            self.finishedAttemptIDs.contains(attemptID)
        }
        stepAttemptLines.append("{\"attempt\":\(attemptID),\"step\":\(step)}")
        try TranscriptionBenchmarkFiles.writeText(
            stepAttemptLines.joined(separator: "\n") + "\n",
            named: "steps.jsonl", to: options.outputDirectory)
        try await Task.sleep(for: Self.settleDuration)
        try await wait(until: limit, for: "queued coaching attempts to finish") {
            self.startedAttemptIDs.isSubset(of: self.finishedAttemptIDs)
        }
    }

    private func wait(
        until limit: Date, for description: String, _ condition: () -> Bool
    ) async throws {
        while !condition() {
            try checkAbort()
            if !expectsSessionEnd, let sessionEnd {
                throw Failure.unexpectedSessionEnd(String(describing: sessionEnd))
            }
            let now = Date()
            guard now < limit, now < runDeadline else { throw Failure.timedOut(description) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func checkAbort() throws {
        if FileManager.default.fileExists(
            atPath: options.outputDirectory.appendingPathComponent("abort").path) {
            throw Failure.aborted
        }
    }

    private func note(_ event: CoachingAttemptAuditEvent) {
        switch event {
        case .started(let started):
            attemptEvents.append(.started(started))
        case .finished(let finished):
            attemptEvents.append(.finished(id: finished.attemptID))
        }
    }

    private func firstStartedAttempt(since mark: Int, matching: LiveE2EAttemptMatch) -> Int? {
        for event in attemptEvents.dropFirst(mark) {
            if case .started(let started) = event, matching.matches(started) { return started.attemptID }
        }
        return nil
    }

    private var startedAttemptIDs: Set<Int> {
        Set(attemptEvents.compactMap { if case .started(let started) = $0 { started.attemptID } else { nil } })
    }

    private var finishedAttemptIDs: Set<Int> {
        Set(attemptEvents.compactMap { if case .finished(let id) = $0 { id } else { nil } })
    }

    private func writeFailure(_ message: String) {
        var object: [String: Any] = ["schemaVersion": 1, "status": "failed", "error": message]
        if let currentStep { object["step"] = currentStep }
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? TranscriptionBenchmarkFiles.write(
            data, named: "live-e2e-error.json", to: options.outputDirectory)
    }

    private static func stream(for speaker: Speaker) -> AudioTimeline.Stream {
        speaker == .me ? .microphone : .system
    }

    // MARK: - BrainCompositionHost

    var liveCoachDriver: CoachDriver? { composition?.coachDriver }
    var liveSessionDirectory: URL? { artifacts.currentSessionDir }
    var liveSessionEvidence: FileSessionAudit? { artifacts.sessionAudit }
    var isTranscriptionLive: Bool { composition?.isTranscriptionLive ?? false }

    func reportBrainError(
        _ error: UserFacingError, context: UserFacingError.PresentationContext
    ) {
        errorReporter.reportImmediately(error, context: context)
    }

    func brainTargetDidChange(_ target: BrainTarget?) {}

    func brainRecoveryDidChange(_ provider: BrainProvider?) {
        composition?.brainRecoveryDidChange(provider)
    }

    func brainCycleDidFail(_ provider: BrainProvider) {
        composition?.brainCycleDidFail(provider)
    }
}
#endif
