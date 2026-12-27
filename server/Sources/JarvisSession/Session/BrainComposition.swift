import Foundation
import JarvisBrainProviders
import JarvisCore

@MainActor
public protocol BrainCompositionHost: AnyObject {
    var liveCoachDriver: CoachDriver? { get }
    var liveSessionDirectory: URL? { get }
    var liveSessionEvidence: FileSessionAudit? { get }
    var isTranscriptionLive: Bool { get }
    func reportBrainError(
        _ error: UserFacingError, context: UserFacingError.PresentationContext)
    func brainTargetDidChange(_ target: BrainTarget?)
    func brainRecoveryDidChange(_ provider: BrainProvider?)
    func brainCycleDidFail(_ provider: BrainProvider)
}

@MainActor
public final class BrainComposition {
    public let preferences: BrainPreferences
    let supervisor: LocalProxySupervisor
    private let secrets: any SecretStore
    private unowned let host: BrainCompositionHost
    private let send: BrainAccessor.Sender?
    private var sessionSavesConversations = Defaults.Brain.saveConversations

    public init(
        secrets: any SecretStore,
        host: BrainCompositionHost,
        supervisor: LocalProxySupervisor,
        preferences: BrainPreferences = BrainPreferences(),
        send: BrainAccessor.Sender? = nil
    ) {
        self.secrets = secrets
        self.host = host
        self.supervisor = supervisor
        self.preferences = preferences
        self.send = send
    }

    /// Leaves the active target nil rather than the primary: the primary may be skipped as
    /// unavailable, and an early edit would then record a change away from a provider that never
    /// ran.
    public func sessionWillStart(saveConversations: Bool) {
        sessionSavesConversations = saveConversations
        activeBrainTarget = nil
        pendingBrainChangeFrom = nil
    }

    /// Deliberately leaves the helper running: it also serves Settings and the next Start.
    public func sessionDidStop() {
        activeBrainTarget = nil
        pendingBrainChangeFrom = nil
    }

    private var activeBrainTarget: BrainTarget?
    private var pendingBrainChangeFrom: BrainTarget?
    private var brainUpdateRevision = 0
    public var onProxyReadiness: ((LocalProxySupervisor.Readiness) -> Void)?
    public var onSubscriptionFailure: (() -> Void)?

    /// Nil when the route has no subscription target, so such a route never starts the helper.
    public func proxyReadiness(for route: BrainRoute, preparingStart: Bool = false) async -> LocalProxySupervisor.Readiness? {
        guard route.targets.contains(where: { $0.provider.servedByLocalProxy }) else { return nil }
        let providers = preparingStart ? Set(route.targets.map(\.provider)) : []
        return await supervisor.readiness(refreshing: providers)
    }

    public func savedKeys(for route: BrainRoute) -> [Credential: String] {
        var keys: [Credential: String] = [:]
        for credential in route.requiredCredentials {
            if let key = secrets.apiKey(for: credential), !key.isEmpty { keys[credential] = key }
        }
        return keys
    }

    public func availability(
        for route: BrainRoute,
        proxy: LocalProxySupervisor.Readiness?,
        keys: [Credential: String]
    ) -> BrainRouteAvailability {
        let proxy = proxy ?? .unavailable(reason: "isn't running")
        let subscriptions = Dictionary(uniqueKeysWithValues: route.targets
            .filter { $0.provider.servedByLocalProxy }.map { target in
                (target, proxy.unavailability(for: target)
                    .map { BrainRouteAvailability.ConnectionHealth.unavailable($0) } ?? .ready)
            })
        return BrainRouteAvailability(
            route: route, availableCredentials: Set(keys.keys), subscriptions: subscriptions)
    }

    public func makeConfiguredRoute(
        _ route: BrainRoute,
        proxy: LocalProxySupervisor.Readiness?,
        keys: [Credential: String],
        effort: ReasoningEffort,
        sessionDirectory: URL
    ) -> ConfiguredBrainRoute {
        let factory = BrainClientFactory(
            keys: keys, proxyEndpoint: proxy?.endpoint, traffic: host.liveSessionEvidence,
            saveConversations: sessionSavesConversations,
            send: send)
        let availability = availability(for: route, proxy: proxy, keys: keys)
        let targets = route.targets.map { target -> ConfiguredBrainTarget in
            if let failure = availability.failure(for: target) {
                return ConfiguredBrainTarget(unavailable: target, failure: failure)
            }
            let clients = factory.makeClients(for: target, effort: effort)
            return ConfiguredBrainTarget(
                target: target, brain: clients.coach, summarizer: clients.summarizer)
        }

        return ConfiguredBrainRoute(
            targets: targets,
            onSelected: { [weak self] target in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else {
                    jlog("Jarvis: ignoring target selection from a stopped or superseded session.")
                    return
                }
                if let previous = self.pendingBrainChangeFrom {
                    self.host.liveSessionEvidence?.record(.brainChangeApplied(
                        previous: previous.provider,
                        current: target.provider))
                    self.pendingBrainChangeFrom = nil
                }
                self.activeBrainTarget = target
                self.host.brainTargetDidChange(target)
            },
            onAdvanced: { [weak self] previous, current, failure in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else {
                    jlog("Jarvis: ignoring route transition from a stopped or superseded session.")
                    return
                }
                self.host.liveSessionEvidence?.record(.brainRouteAdvanced(
                    previous: previous.provider, current: current.provider, failure: failure))
                self.refreshSubscriptionHealth(after: failure)
            },
            onSkipped: { [weak self] _, failure in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else {
                    jlog("Jarvis: ignoring unavailable-target notice from a stopped session.")
                    return
                }
                self.host.liveSessionEvidence?.record(
                    .brainRouteTargetSkipped(failure: failure))
            },
            onRecoveryChanged: { [weak self] provider in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else { return }
                self.host.brainRecoveryDidChange(provider)
            },
            onExhausted: { [weak self] target, failure in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else {
                    jlog("Jarvis: ignoring route exhaustion from a stopped or superseded session.")
                    return
                }
                self.host.brainCycleDidFail(target.provider)
                self.refreshSubscriptionHealth(after: failure)
            },
            onTerminated: { [weak self] target, failure in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else { return }
                self.host.reportBrainError(
                    .brainRouteExhausted(target: target, failure: failure), context: .runtime)
            },
            onRecoveryExpired: { [weak self] failure in
                guard let self, self.host.liveCoachDriver != nil,
                      self.host.liveSessionDirectory == sessionDirectory else { return }
                self.host.reportBrainError(.brainRecoveryExpired(failure: failure), context: .runtime)
            })
    }

    public enum RunningBrainUpdate: Equatable {
        case topologyEdit
        case effortEdit
        case credentialRefresh
    }

    private func refreshSubscriptionHealth(after failure: ProviderFailure) {
        guard case .brain(let provider) = failure.source, provider.servedByLocalProxy,
              failure.category == .authentication, failure.disposition == .permanent else { return }
        onSubscriptionFailure?()
    }

    public func applyBrainPreferencesToRunningSession(
        savedKey: (credential: Credential, key: String)? = nil,
        update: RunningBrainUpdate
    ) async {
        guard host.liveCoachDriver != nil, host.isTranscriptionLive,
              let sessionDirectory = host.liveSessionDirectory
        else { return }
        // Two saves can resume out of order after awaiting the helper; the older must not install a
        // replaced API key.
        brainUpdateRevision += 1
        let revision = brainUpdateRevision
        let proxy = await proxyReadiness(for: preferences.route)
        guard let coachDriver = host.liveCoachDriver,
              host.isTranscriptionLive,
              host.liveSessionDirectory == sessionDirectory,
              revision == brainUpdateRevision,
              proxy != .superseded
        else { return }
        let route = preferences.route
        var keys = savedKeys(for: route)
        if let savedKey { keys[savedKey.credential] = savedKey.key.isEmpty ? nil : savedKey.key }
        let provider = route.primary.provider
        // Refuse only an effort edit: rebuilding on a failed probe would retire working
        // subscription clients. A credential refresh swaps only the clients that use the saved
        // key, so refusing it would drop the key.
        let servesSubscription = route.targets.contains { $0.provider.servedByLocalProxy }
        if update == .effortEdit, servesSubscription, proxy?.endpoint == nil {
            jlog("Jarvis: skipped a brain refresh — the sign-in service didn't answer; "
                 + "the running route keeps its clients.")
            host.liveSessionEvidence?.record(.settingsChangeNotApplied)
            return
        }
        if let proxy { onProxyReadiness?(proxy) }
        if update == .topologyEdit, let failure = availability(for: route, proxy: proxy, keys: keys).blockingFailure {
            jlog("Jarvis: can't apply brain settings — no target in the route can coach: "
                 + failure.activitySentence)
            host.liveSessionEvidence?.record(.settingsChangeNotApplied)
            host.reportBrainError(.brainRouteUnavailable(failure: failure), context: .runtime)
            return
        }
        // Only topology edits replace route availability. An effort or key edit must preserve
        // working subscription clients through a transient credential-health failure.
        let availability: LocalProxySupervisor.Readiness?
        if update == .topologyEdit {
            availability = proxy
        } else if let endpoint = proxy?.endpoint {
            availability = .ready(endpoint, signedIn: Set(BrainProvider.allCases))
        } else {
            availability = proxy
        }
        let configuredRoute = makeConfiguredRoute(
            route,
            proxy: availability,
            keys: keys,
            effort: preferences.effort,
            sessionDirectory: sessionDirectory)
        switch update {
        case .topologyEdit:
            if pendingBrainChangeFrom == nil {
                pendingBrainChangeFrom = activeBrainTarget
            }
            coachDriver.updateBrainRoute(configuredRoute)
            let model = route.primary.model ?? BrainModelCatalog.defaultModel(for: provider)
            jlog("Jarvis: brain settings will apply on the next turn — \(provider.displayName), "
                 + "\(model.displayName), \(preferences.effort.displayName) effort.")
        case .effortEdit:
            guard coachDriver.reconfigureBrainRouteClients(configuredRoute) else {
                jlog("Jarvis: skipped stale effort refresh after the route topology changed.")
                return
            }
            jlog("Jarvis: reasoning effort will apply on the next coaching attempt.")
        case .credentialRefresh:
            guard let credential = savedKey?.credential else { return }
            let refreshed = Set(BrainProvider.allCases.filter { $0.credential == credential })
            guard coachDriver.refreshBrainRouteClients(configuredRoute, for: refreshed) else {
                jlog("Jarvis: skipped a stale key refresh after the route topology changed.")
                return
            }
            jlog("Jarvis: the saved \(credential.displayName) key will apply to "
                 + refreshed.map(\.displayName).sorted().joined(separator: ", ")
                 + " on the next coaching attempt.")
        }
    }

    func applySavedKey(_ key: String, for credential: Credential) {
        guard preferences.route.targets.contains(where: { $0.provider.credential == credential }) else {
            jlog("Jarvis: the saved \(credential.displayName) key applies to future transcription connections only.")
            return
        }
        Task {
            await applyBrainPreferencesToRunningSession(
                savedKey: (credential, key), update: .credentialRefresh)
        }
    }
}
