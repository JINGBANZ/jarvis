import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import JarvisCore
import JarvisProcess
#if canImport(os)
import os
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// Design: wiki/architecture.md#subscription-targets-through-the-bundled-proxy
/// The helper is one Go process that forks nothing, so plain `Process` signals are enough: no
/// process group, no escalation beyond one SIGKILL.
public actor LocalProxySupervisor {
    public struct Endpoint: Sendable, Equatable {
        public let baseURL: URL
        public let key: String
        public var responsesURL: URL { baseURL.appendingPathComponent("v1/responses") }
        public var messagesURL: URL { baseURL.appendingPathComponent("v1/messages") }
        public var modelsURL: URL { baseURL.appendingPathComponent("v1/models") }
    }

    public enum State: Sendable, Equatable {
        case stopped
        case starting
        case running(Endpoint)
        /// `reason` completes the sentence "the sign-in service ...".
        case failed(reason: String)
    }

    public enum Readiness: Sendable, Equatable {
        case superseded
        case unavailable(reason: String)
        case ready(Endpoint, signedIn: Set<BrainProvider>, failures: [BrainProvider: ProviderFailure] = [:],
                   modelCooldowns: [BrainTarget: ProviderFailure] = [:])

        public var signedIn: Set<BrainProvider> {
            if case .ready(_, let providers, _, _) = self { providers } else { [] }
        }

        public var endpoint: Endpoint? {
            if case .ready(let endpoint, _, _, _) = self { endpoint } else { nil }
        }

        public func unavailability(for target: BrainTarget) -> ProviderFailure? {
            if let failure = unavailability(for: target.provider) { return failure }
            guard case .ready(_, _, _, let cooldowns) = self else { return nil }
            return cooldowns[BrainTarget(provider: target.provider, modelID: LocalProxyCredential.modelKey(target.modelID))]
        }

        /// Account-wide health; model cooldowns affect only target availability.
        public func unavailability(for provider: BrainProvider) -> ProviderFailure? {
            switch self {
            case .superseded:
                return ProviderFailure(
                    source: .brain(provider), stage: .process, category: .unavailable,
                    disposition: .temporary, identity: .init(), message: "Credential check was superseded.")
            case .unavailable(let reason):
                return ProviderFailure(
                    source: .brain(provider), stage: .process, category: .unavailable,
                    disposition: .temporary, identity: .init(),
                    message: "the sign-in service \(reason)")
            case .ready(_, let signedIn, let failures, _):
                if let failure = failures[provider] { return failure }
                guard !signedIn.contains(provider) else { return nil }
                return ProviderFailure(
                    source: .brain(provider), stage: .process, category: .authentication,
                    disposition: .permanent, identity: .init(), message: "")
            }
        }
    }

    private static let readinessDeadline: Duration = .seconds(10)
    private static let restartDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(15)]
    private static let crashWindow: TimeInterval = 10 * 60
    private static let stopGrace: Duration = .seconds(3)

    public nonisolated let executable: URL?
    public nonisolated let home: URL
    private let processLauncher: any ProcessLaunching
    private let clock: any _Concurrency.Clock<Swift.Duration>
    // Fresh per instance; never persisted outside this launch's owner-only configuration.
    private let key = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }
        .joined()
    private let managementKey = UUID().uuidString
    private var credentialRevision = 0

    public private(set) var state: State = .stopped
    private var port: Int?
    private var process: Process?
    private var generation = 0
    private var helperRunning = false
    private var lastExitStatus: Int32?
    private var stopping = false
    private var crashes: [Date] = []
    private var startTask: Task<State, Never>?
    private var restartTask: Task<Void, Never>?
    private var clearedLeftovers = false
    /// Read by `terminateNow()`, which Quit calls from outside the actor.
    private nonisolated let helperPID = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    /// Every open sign-in, so Quit ends them too. A set: Codex and Claude can sign in at once.
    private nonisolated let signInPIDs = OSAllocatedUnfairLock<Set<Int32>>(initialState: [])

    /// Owner-only: holds the helper's credential files.
    public nonisolated var authDirectory: URL { home.appendingPathComponent("auth", isDirectory: true) }
    private nonisolated var runDirectory: URL { home.appendingPathComponent("run", isDirectory: true) }
    /// Named by Jarvis's process id, so a development build and a release never rewrite each
    /// other's configuration, which the helper would hot-reload.
    public nonisolated var configURL: URL {
        runDirectory.appendingPathComponent("config-\(ProcessInfo.processInfo.processIdentifier).yaml")
    }
    private nonisolated var pidURL: URL {
        runDirectory.appendingPathComponent("helper-\(ProcessInfo.processInfo.processIdentifier).pid")
    }

    /// Nil only outside a built app with no `JARVIS_PROXY_EXECUTABLE` override.
    public static func bundledExecutable() -> URL? {
        Bundle.main.url(forAuxiliaryExecutable: "cliproxyapi")
            ?? ProcessInfo.processInfo.environment["JARVIS_PROXY_EXECUTABLE"].map {
                URL(fileURLWithPath: $0)
            }
    }

    public init(executable: URL?, home: URL, clock: any _Concurrency.Clock<Swift.Duration> = ContinuousClock(),
                launcher: any ProcessLaunching = NativeProcessLauncher()) {
        self.executable = executable
        self.home = home
        self.clock = clock
        self.processLauncher = launcher
    }

    /// Callers arriving mid-start wait for that start. Clears a crash streak that gave up.
    @discardableResult
    public func ensureRunning() async -> State {
        if case .running = state { return state }
        if let startTask { return await startTask.value }
        crashes.removeAll()
        restartTask?.cancel()
        restartTask = nil
        return await start()
    }

    /// Starts the helper if needed.
    public func readiness(refreshing providers: Set<BrainProvider> = []) async -> Readiness {
        switch await ensureRunning() {
        case .running(let endpoint):
            let launched = generation
            let revision = credentialRevision
            do {
                // Models prove liveness only: the helper can list them for rejected credentials.
                try await Self.probeModels(at: endpoint)
                var credentials: [LocalProxyCredential]
                do {
                    credentials = try await credentialHealth(at: endpoint)
                } catch {
                    return launched == generation && revision == credentialRevision && !stopping
                        ? unknownHealth(at: endpoint) : .superseded
                }
                for provider in providers.sorted(by: { $0.rawValue < $1.rawValue }) {
                    let matches = matchingCredentials(for: provider, in: credentials)
                    guard matches.count == 1, let credential = matches.first, credential.needsRefresh else { continue }
                    guard !Task.isCancelled, launched == generation, revision == credentialRevision, !stopping else {
                        return .superseded
                    }
                    await refresh(credential, at: endpoint)
                    do {
                        credentials = try await credentialHealth(at: endpoint)
                    } catch {
                        return launched == generation && revision == credentialRevision && !stopping
                            ? unknownHealth(at: endpoint) : .superseded
                    }
                }
                guard !Task.isCancelled, launched == generation, revision == credentialRevision, !stopping else {
                    return .superseded
                }
                var signedIn: Set<BrainProvider> = []
                var failures: [BrainProvider: ProviderFailure] = [:]
                var modelCooldowns: [BrainTarget: ProviderFailure] = [:]
                for provider in BrainProvider.allCases where provider.servedByLocalProxy {
                    let matches = matchingCredentials(for: provider, in: credentials)
                    if matches.count > 1 {
                        failures[provider] = ProviderFailure(
                            source: .brain(provider), stage: .process, category: .configuration,
                            disposition: .permanent, identity: .init(),
                            message: "Only one subscription account is supported.")
                    } else if let credential = matches.first {
                        if let failure = credential.unavailability(for: provider) { failures[provider] = failure }
                        else {
                            signedIn.insert(provider)
                            modelCooldowns.merge(credential.modelCooldowns(for: provider)) { _, latest in latest }
                        }
                    }
                }
                return .ready(endpoint, signedIn: signedIn, failures: failures, modelCooldowns: modelCooldowns)
            } catch {
                guard launched == generation, revision == credentialRevision, !stopping else { return .superseded }
                // A cancelled probe throws too; don't mistake it for a mute helper and kill it.
                guard !Task.isCancelled, !(error is CancellationError) else {
                    return .unavailable(reason: "isn't running")
                }
                // Left `.running`, a mute helper would never be replaced. Set `stopping` first:
                // the wait suspends, and `helperExited` would otherwise count a crash. The port
                // stays, since live sessions were composed against it.
                jlog("Jarvis proxy: the helper stopped answering — \(error.localizedDescription)")
                stopping = true
                if let pid = helperPID.withLock({ $0 }) { await terminateHelper(pid) }
                publish(.failed(reason: "stopped answering"))
                return .unavailable(reason: "stopped answering")
            }
        case .failed(let reason):
            return .unavailable(reason: reason)
        case .stopped, .starting:
            return .unavailable(reason: "isn't running")
        }
    }

    /// Nil when the helper cannot start.
    public func makeSignIn() async -> LocalProxySignIn? {
        credentialRevision += 1
        guard case .running = await ensureRunning(), let executable else { return nil }
        return LocalProxySignIn(executable: executable, configURL: configURL,
                                authDirectory: authDirectory, signInPIDs: signInPIDs,
                                launcher: processLauncher)
    }

    public func credentialsDidChange() {
        credentialRevision += 1
    }

    public nonisolated func accountFiles(for provider: BrainProvider) -> [LocalProxyAccountFile] {
        LocalProxyAccountFile.all(in: authDirectory, for: provider)
    }

    /// The running helper notices the deleted files and stops serving that subscription.
    public func signOut(_ provider: BrainProvider) throws {
        credentialRevision += 1
        for file in accountFiles(for: provider) {
            try FileManager.default.removeItem(at: file.url)
        }
    }

    public func stop() async {
        stopping = true
        restartTask?.cancel()
        restartTask = nil
        if helperRunning, let pid = helperPID.withLock({ $0 }) {
            await terminateHelper(pid)
        }
        try? FileManager.default.removeItem(at: configURL)
        try? FileManager.default.removeItem(at: pidURL)
        publish(.stopped)
    }

    /// An allowlist on purpose: the helper reads `PGSTORE_DSN`, `OBJECTSTORE_*`, and `HTTPS_PROXY`,
    /// which would move credentials or traffic off this Mac. It needs no inherited API key either.
    static func helperEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        return ["HOME", "PATH", "TMPDIR", "LANG"].reduce(into: [:]) { environment, name in
            environment[name] = inherited[name]
        }
    }

    /// Every path that gives up on a helper goes through here, so none leaves it holding the port.
    private func terminateHelper(_ pid: Int32) async {
        kill(pid, SIGTERM)
        let deadline = ContinuousClock.now + Self.stopGrace
        while helperRunning, ContinuousClock.now < deadline {
            // When cancelled, this throws without suspending. Spinning would starve `helperExited`.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        }
        if helperRunning { kill(pid, SIGKILL) }
    }

    /// For Quit: signals without waiting. The next launch removes the configuration this leaves.
    public nonisolated func terminateNow() {
        if let pid = helperPID.withLock({ $0 }) { kill(pid, SIGTERM) }
        for pid in signInPIDs.withLock({ $0 }) { kill(pid, SIGTERM) }
    }

    // MARK: - Lifecycle

    private func start() async -> State {
        let task = Task { await self.launchAndAwaitReady() }
        startTask = task
        let result = await task.value
        startTask = nil
        return result
    }

    private func launchAndAwaitReady() async -> State {
        guard let executable else {
            publish(.failed(reason: "is missing from this build"))
            return state
        }
        stopping = false
        publish(.starting)
        let endpoint: Endpoint
        do {
            try Self.makeOwnerOnlyDirectory(home)
            try Self.makeOwnerOnlyDirectory(authDirectory)
            try Self.makeOwnerOnlyDirectory(runDirectory)
            Self.lockHelperLogs(in: authDirectory)
            if !clearedLeftovers {
                clearedLeftovers = true
                clearLeftovers(of: executable)
            }
            let port = try self.port ?? Self.freePort()
            self.port = port
            try writeConfiguration(port: port)
            try launch(executable)
            endpoint = Endpoint(baseURL: URL(string: "http://127.0.0.1:\(port)")!, key: key)
        } catch {
            jlog("Jarvis proxy: couldn't start the helper — \(error.localizedDescription)")
            port = nil
            publish(.failed(reason: "couldn't start"))
            return state
        }
        return await awaitReady(endpoint)
    }

    private func launch(_ executable: URL) throws {
        generation += 1
        let launched = generation
        let process = Process()
        process.executableURL = executable
        // `-local-model` keeps the model catalog embedded instead of fetched at every start.
        process.arguments = ["-config", configURL.path, "-local-model"]
        process.environment = Self.helperEnvironment()
        // The helper writes its own rotating logs; nothing reads its console.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] exited in
            let status = exited.terminationStatus
            Task { await self?.helperExited(generation: launched, status: status) }
        }
        try processLauncher.launch(process) {
            self.process = process
            helperRunning = true
            lastExitStatus = nil
            let pid = process.processIdentifier
            helperPID.withLock { $0 = pid }
            try? Data("\(pid)\n".utf8).write(to: pidURL)
        }
    }

    private func awaitReady(_ endpoint: Endpoint) async -> State {
        let launched = generation
        let deadline = ContinuousClock.now + Self.readinessDeadline
        var problem = "it didn't answer"
        while ContinuousClock.now < deadline {
            guard launched == generation, !stopping else { return state }
            guard helperRunning else {
                let status = lastExitStatus.map { " with status \($0)" } ?? ""
                // Another process may hold the port now, so the next start picks a new one.
                port = nil
                publish(.failed(reason: "stopped\(status) while starting"))
                return state
            }
            do {
                try await Self.probeModels(at: endpoint)
                guard launched == generation, !stopping else { return state }
                // `helperExited` leaves an exit during a start to the start, so an exit during the
                // probe must fail it at the loop's top rather than publish `.running` or nothing.
                guard helperRunning else { continue }
                publish(.running(endpoint))
                return state
            } catch {
                problem = error.localizedDescription
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        // Wait so a helper ignoring the signal can't hold the port the next launch binds.
        if let pid = helperPID.withLock({ $0 }) { await terminateHelper(pid) }
        // Transport detail belongs in the debug log; Activity gets the fixed reason.
        jlog("Jarvis proxy: the helper didn't answer in time — \(problem)")
        port = nil
        publish(.failed(reason: "didn't start in time"))
        return state
    }

    private func helperExited(generation exited: Int, status: Int32) {
        guard exited == generation else { return }
        helperRunning = false
        lastExitStatus = status
        process = nil
        helperPID.withLock { $0 = nil }
        // A start in progress reads the exit itself, and a stop publishes its own state.
        guard case .running = state, !stopping else { return }

        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < Self.crashWindow }
        guard crashes.count < Self.restartDelays.count else {
            publish(.failed(reason: "keeps stopping"))
            return
        }
        let delay = Self.restartDelays[crashes.count]
        crashes.append(now)
        publish(.stopped)
        restartTask = Task { [clock] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.restartAfterCrash()
        }
    }

    private func restartAfterCrash() async {
        restartTask = nil
        guard state == .stopped, !stopping, startTask == nil else { return }
        _ = await start()
    }

    private func publish(_ new: State) {
        state = new
    }

    // MARK: - Files

    /// The helper creates its logs directory world-readable, and older builds left failed-call
    /// bodies (transcript and screen text) there. Narrow it and remove those dumps on every start.
    private static func lockHelperLogs(in authDirectory: URL) {
        let logs = authDirectory.appendingPathComponent("logs", isDirectory: true)
        let manager = FileManager.default
        guard manager.fileExists(atPath: logs.path) else { return }
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logs.path)
        let files = (try? manager.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("error-")
            || file.pathExtension == "tmp" {
            try? manager.removeItem(at: file)
        }
    }

    /// Every value Jarvis depends on is set here rather than left to the helper's defaults.
    private func writeConfiguration(port: Int) throws {
        let yaml = """
        host: "127.0.0.1"
        port: \(port)
        auth-dir: "\(authDirectory.path)"
        api-keys:
          - "\(key)"
        debug: false
        # No request or response body ever reaches disk. A coaching request carries the transcript
        # and the captured screen text, and the helper writes a failed call's body to its own logs
        # directory, outside the session that owns that data. This flag is what keeps its
        # request-logging middleware from being installed at all (CLIProxyAPI `server.go`).
        commercial-mode: true
        logging-to-file: true
        logs-max-total-size-mb: 20
        error-logs-max-files: 2
        usage-statistics-enabled: false
        proxy-url: ""
        disable-image-generation: true
        disable-claude-cloak-mode: false
        remote-management:
          allow-remote: false
          secret-key: "\(managementKey)"
          disable-control-panel: true
          disable-auto-update-panel: true

        """
        _ = FileManager.default.createFile(
            atPath: configURL.path, contents: Data(yaml.utf8), attributes: [.posixPermissions: 0o600])
        // `createFile` keeps an existing file's mode; set it for a configuration left from before.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    /// A Jarvis that crashed leaves its helper running. Signal it only once proven to be this
    /// executable, and keep the files of any Jarvis still running.
    private nonisolated func clearLeftovers(of executable: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: runDirectory, includingPropertiesForKeys: nil)) ?? []
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func owner(of file: URL) -> Int32? {
            let stem = file.deletingPathExtension().lastPathComponent
            guard let separator = stem.lastIndex(of: "-"),
                  let owner = Int32(stem[stem.index(after: separator)...]),
                  owner != ownPID, kill(owner, 0) != 0, errno == ESRCH else { return nil }
            return owner
        }
        // The other build's helper (dev or release) isn't ours; its files are how it's found.
        var keep: Set<Int32> = []
        for file in files where file.pathExtension == "pid" {
            guard let owner = owner(of: file),
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  let helper = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  kill(helper, 0) == 0 || errno != ESRCH else { continue }
            if Self.executablePath(of: helper) == executable.resolvingSymlinksInPath().path {
                kill(helper, SIGTERM)
            } else {
                keep.insert(owner)
            }
        }
        for file in files {
            guard let owner = owner(of: file), !keep.contains(owner) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func executablePath(of pid: Int32) -> String? {
        #if canImport(Darwin)
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let path = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        #else
        return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
        #endif
    }

    private static func makeOwnerOnlyDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    // MARK: - Network

    private func matchingCredentials(for provider: BrainProvider, in credentials: [LocalProxyCredential]) -> [LocalProxyCredential] {
        guard case .localProxy(let identity, _, _) = provider.descriptor.access else { return [] }
        return credentials.filter {
            guard ($0.provider ?? $0.type) == identity else { return false }
            // Deleted credentials can linger in the helper's memory until its watcher catches up.
            return $0.name == URL(fileURLWithPath: $0.name).lastPathComponent
                && FileManager.default.fileExists(atPath: authDirectory.appendingPathComponent($0.name).path)
        }
    }

    private func credentialHealth(at endpoint: Endpoint) async throws -> [LocalProxyCredential] {
        struct List: Decodable { let files: [LocalProxyCredential] }
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("v8/management/credentials"),
                                 timeoutInterval: 2)
        request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProbeFailure(errorDescription: "credential health unavailable")
        }
        return try JSONDecoder().decode(List.self, from: data).files
    }

    private func unknownHealth(at endpoint: Endpoint) -> Readiness {
        .ready(endpoint, signedIn: [], failures: Dictionary(uniqueKeysWithValues:
            BrainProvider.allCases.filter(\.servedByLocalProxy).map { provider in
                (provider, ProviderFailure(
                    source: .brain(provider), stage: .process, category: .unavailable,
                    disposition: .temporary, identity: .init(),
                    message: "The sign-in service couldn't determine credential health."))
            }))
    }

    private func refresh(_ credential: LocalProxyCredential, at endpoint: Endpoint) async {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("v8/management/credentials/refresh"),
                                 timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "name": credential.name, "auth_index": credential.auth_index ?? "",
        ])
        // The refresh response contains token metadata. Discard it and re-read passive health.
        let refreshRequest = request
        try? await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { _ = try await URLSession.shared.data(for: refreshRequest) }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                throw URLError(.timedOut)
            }
            _ = try await group.next()
        }
    }

    /// Another process could take the port before the helper binds; that start then fails.
    private static func freePort() throws -> Int {
        #if canImport(Darwin)
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #else
        let socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard socket >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(socket) }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(socket, $0, &length)
            }
        }
        guard named == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private struct ModelList: Decodable {
        struct Model: Decodable {
            let id: String
        }
        let data: [Model]
    }

    private struct ProbeFailure: LocalizedError {
        let errorDescription: String?
    }

    /// This endpoint checks helper liveness, not upstream authentication.
    private static func probeModels(at endpoint: Endpoint) async throws {
        var request = URLRequest(url: endpoint.modelsURL, timeoutInterval: 2)
        request.setValue("Bearer \(endpoint.key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw ProbeFailure(errorDescription: "HTTP \(status)")
        }
        _ = try JSONDecoder().decode(ModelList.self, from: data)
    }
}
