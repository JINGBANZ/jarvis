import Foundation
import JarvisBrainProviders
import JarvisCore
import JarvisProcess
import JarvisSession
import NIOCore

/// The one Jarvis behind the routes: the live session, the saved settings, and what every frontend is told.
@MainActor
final class JarvisService {
    let events = EventHub()
    let preferences: Preferences
    let secretFile: FileSecretStore
    let secrets: ChainedSecretStore
    let supervisor: LocalProxySupervisor
    let signIns: SubscriptionSignIns
    let references: ReferenceRuntime
    let artifacts: SessionArtifacts
    let readiness = JarvisReadiness()
    let sessionStart: SessionStart
    let microphone = MicrophonePlacement()

    private(set) lazy var overlay = EventOverlay(events: events)
    private(set) lazy var brain = BrainComposition(
        secrets: secrets, host: self, supervisor: supervisor, preferences: preferences.brain)
    private(set) lazy var errorReporter = ErrorReporter { [events] error, asAlert in
        events.send(NoticeEvent(title: error.title, message: error.message, alert: asAlert))
    }
    private(set) lazy var composition = makeComposition()

    /// Set while a session is live, and new for every one.
    private(set) var session: UUID?
    private(set) var audio: PostedAudioSource?
    private(set) var screen: RequestedScreenCapture?
    var activeTarget: BrainTarget? { didSet { publishState() } }
    private var publishedState: StateEvent?
    private var heartbeat: Task<Void, Never>?

    init(defaults: UserDefaults, dataDirectory: URL? = nil, launcher: any ProcessLaunching = NativeProcessLauncher()) {
        preferences = Preferences(defaults: defaults)
        secretFile = FileSecretStore(directoryURL: dataDirectory)
        secrets = ChainedSecretStore([secretFile, EnvSecretStore()])
        let home = secretFile.directoryURL
        supervisor = LocalProxySupervisor(
            executable: LocalProxySupervisor.bundledExecutable(),
            home: home.appendingPathComponent("proxy", isDirectory: true), launcher: launcher)
        signIns = SubscriptionSignIns(supervisor: supervisor)
        references = ReferenceRuntime(home: home.appendingPathComponent("references", isDirectory: true), launcher: launcher)
        artifacts = SessionArtifacts(baseDirectory: dataDirectory.map { $0.appendingPathComponent("sessions") })
        sessionStart = SessionStart(readiness: readiness)

        errorReporter.onFatal = { [weak self] reason in self?.stop(reason: reason) }
        composition.onReadinessStatusChanged = { [weak self] _ in self?.publishState() }
        brain.onProxyReadiness = { [weak self] in self?.signIns.record($0) }
        brain.onSubscriptionFailure = { [weak self] in self?.signIns.refresh(replacingPending: true) }
        signIns.observe { [weak self] in self.map { $0.events.send($0.subscriptions) } }
        configureReferences()
        if preferences.brain.route.targets.contains(where: { $0.provider.servedByLocalProxy }) {
            Task { await supervisor.ensureRunning() }
        }
        heartbeat = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(15))) != nil { self?.publishState(evenUnchanged: true) }
        }
    }

    private func makeComposition() -> SessionComposition {
        SessionComposition(
            brain: brain, referenceLibrary: references.library, artifacts: artifacts, overlayBox: overlay,
            readiness: readiness, errorReporter: errorReporter,
            microphoneProximity: { [microphone] in microphone.proximity },
            makeScreenCapture: { [unowned self] _ in
                let screen = RequestedScreenCapture { [events] request in
                    Task { @MainActor in
                        switch request {
                        case .wanted(let id): events.send(ScreenRequestEvent(id: id))
                        case .cancelled(let id): events.send(ScreenCancelledEvent(id: id))
                        }
                    }
                }
                self.screen = screen
                return screen
            },
            makeAudioSource: { [unowned self] format, silenceDuration, delivery in
                let audio = PostedAudioSource(format: format, silenceDuration: silenceDuration, delivery: delivery)
                self.audio = audio
                return audio
            })
    }

    // MARK: - What frontends are told

    func listen() -> AsyncStream<ByteBuffer> {
        events.listen(opening: [settings, state, subscriptions, overlay.transcript] + overlay.replies)
    }

    var state: StateEvent {
        StateEvent(readiness.status, session: session, mode: preferences.coachingMode.mode, brain: activeTarget)
    }

    var settings: SettingsPayload { preferences.payload(secrets: secrets) }

    func publishState(evenUnchanged: Bool = false) {
        let state = state
        guard evenUnchanged || state != publishedState else { return }
        publishedState = state
        events.send(state)
    }

    func sessionDidChange(live: Bool) {
        session = live ? UUID() : nil
        if !live { (audio, screen) = (nil, nil) }
        publishState()
    }

    func configureReferences() {
        references.configure(preferences: preferences.brain, sources: preferences.references)
    }

    /// Leaves no helper process behind.
    func shutDown() async {
        heartbeat?.cancel()
        stop(reason: .applicationQuit)
        supervisor.terminateNow()
        await references.stop()
        preferences.save()
    }
}

extension JarvisService: BrainCompositionHost {
    var liveCoachDriver: CoachDriver? { composition.coachDriver }
    var liveSessionDirectory: URL? { artifacts.currentSessionDir }
    var liveSessionEvidence: FileSessionAudit? { artifacts.sessionAudit }
    var isTranscriptionLive: Bool { composition.isTranscriptionLive }

    func reportBrainError(_ error: UserFacingError, context: UserFacingError.PresentationContext) {
        errorReporter.reportImmediately(error, context: context)
    }

    func brainTargetDidChange(_ target: BrainTarget?) { activeTarget = target }
    func brainRecoveryDidChange(_ provider: BrainProvider?) { composition.brainRecoveryDidChange(provider) }
    func brainCycleDidFail(_ provider: BrainProvider) { composition.brainCycleDidFail(provider) }
}
