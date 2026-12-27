import JarvisTestProcesses
import Foundation
import JarvisBrainProviders
import JarvisCore
import Testing
#if canImport(os)
import os
#endif

/// The test serves the model list itself, so a stub script may still be starting when the
/// supervisor reports it running.
@Suite struct LocalProxySupervisorTests {
    private static let openAIModels = #"{"data":[{"id":"gpt-5.6-sol","owned_by":"openai"}]}"#

    private func configuredPort(_ supervisor: LocalProxySupervisor) async throws -> Int {
        let config = supervisor.configURL
        #expect(await eventually { FileManager.default.fileExists(atPath: config.path) })
        let text = try String(contentsOf: config, encoding: .utf8)
        let line = try #require(text.split(separator: "\n").first { $0.hasPrefix("port: ") })
        return try #require(Int(line.dropFirst("port: ".count)))
    }

    /// Records errors instead of rethrowing so the stub helper is always stopped.
    private func withSupervisor(
        script: String,
        clock: any _Concurrency.Clock<Swift.Duration> = ContinuousClock(),
        models: String = openAIModels,
        credentials: String? = nil,
        _ body: (LocalProxySupervisor, LocalProxySupervisor.State, URL) async throws -> Void
    ) async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: script), home: home, clock: clock,
            launcher: TestCommandOwnership.makeLauncher())
        let starting = Task { await supervisor.ensureRunning() }
        var stub: ModelListStub?
        do {
            if let credentials {
                stub = try ModelListStub(port: try await configuredPort(supervisor), respond: { request in
                    (200, request.contains("/v8/management/credentials") ? credentials : models)
                })
            } else {
                stub = try ModelListStub(port: try await configuredPort(supervisor), body: models)
            }
            let state = await starting.value
            try Data("{}".utf8).write(to: supervisor.authDirectory.appendingPathComponent("codex-fixture.json"))
            try await body(supervisor, state, home)
        } catch {
            Issue.record(error)
        }
        await supervisor.stop()
        stub?.stop()
    }

    private func contents(of url: URL) async -> String? {
        _ = await eventually { FileManager.default.fileExists(atPath: url.path) }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    @Test func startsTheHelperWithAnOwnerOnlyConfiguration() async throws {
        try await withSupervisor(script: """
            printf '%s\\n' "$@" > "$(dirname "$0")/arguments.partial"
            mv "$(dirname "$0")/arguments.partial" "$(dirname "$0")/arguments"
            idle
            """) { supervisor, state, home in
            guard case .running(let endpoint) = state else {
                Issue.record("expected the helper to be running, got \(state)")
                return
            }
            let port = try await configuredPort(supervisor)
            #expect(endpoint.baseURL.absoluteString == "http://127.0.0.1:\(port)")
            #expect(endpoint.key.count == 32)

            let config = try String(contentsOf: supervisor.configURL, encoding: .utf8)
            #expect(config.contains("  - \"\(endpoint.key)\""))
            #expect(config.contains("auth-dir: \"\(supervisor.authDirectory.path)\""))
            #expect(config.contains("disable-image-generation: true"))
            #expect(config.contains("disable-control-panel: true"))
            // Without it the helper logs failed-call bodies (transcript, screen text) to its own
            // directory.
            #expect(config.contains("commercial-mode: true"))
            // Privacy settings a helper version bump must not silently re-enable.
            #expect(config.contains("usage-statistics-enabled: false"))
            #expect(config.contains("allow-remote: false"))
            #expect(config.contains("error-logs-max-files: 2"))
            let manager = FileManager.default
            #expect(try manager.attributesOfItem(atPath: supervisor.configURL.path)[.posixPermissions]
                as? Int == 0o600)
            #expect(try manager.attributesOfItem(atPath: supervisor.authDirectory.path)[.posixPermissions]
                as? Int == 0o700)
            #expect(await contents(of: home.appendingPathComponent("arguments"))
                == "-config\n\(supervisor.configURL.path)\n-local-model\n")
        }
    }

    /// Dumps written without `commercial-mode` hold transcript and screen text in a world-readable
    /// directory.
    @Test func startPrunesAndNarrowsTheHelperLogDirectory() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let manager = FileManager.default
        let logs = home.appendingPathComponent("auth/logs", isDirectory: true)
        try manager.createDirectory(at: logs, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o755])
        let dump = logs.appendingPathComponent("error-v1-responses-old.log")
        try Data("Captured screen text evidence".utf8).write(to: dump)
        let spool = logs.appendingPathComponent("request-body-old.tmp")
        try Data("New since last turn".utf8).write(to: spool)
        let ownLog = logs.appendingPathComponent("main.log")
        try Data("started".utf8).write(to: ownLog)

        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: "idle"),
            home: home, clock: ContinuousClock(), launcher: TestCommandOwnership.makeLauncher())
        let starting = Task { await supervisor.ensureRunning() }
        let stub = try ModelListStub(
            port: try await configuredPort(supervisor), body: Self.openAIModels)
        _ = await starting.value

        #expect(!manager.fileExists(atPath: dump.path))
        #expect(!manager.fileExists(atPath: spool.path))
        #expect(manager.fileExists(atPath: ownLog.path))
        #expect(try manager.attributesOfItem(atPath: logs.path)[.posixPermissions] as? Int == 0o700)
        await supervisor.stop()
        stub.stop()
    }

    @Test func readinessNamesTheSubscriptionsTheHelperServes() async throws {
        try await withSupervisor(script: "idle") { supervisor, _, _ in
            let readiness = await supervisor.readiness()
            guard case .ready(_, let signedIn, _, _) = readiness else {
                Issue.record("expected a ready helper, got \(readiness)")
                return
            }
            #expect(signedIn == [.codexSubscription])
            #expect(readiness.unavailability(for: .codexSubscription) == nil)
            let signedOut = try #require(readiness.unavailability(for: .claudeSubscription))
            #expect(signedOut.category == .authentication)
            #expect(signedOut.disposition == .permanent)
            #expect(signedOut.source == .brain(.claudeSubscription))
        }
    }

    @Test func aListedModelDoesNotProveRejectedCredentialsAreUsable() async throws {
        try await withSupervisor(script: "idle", credentials: #"{"files":[{"name":"codex-fixture.json","auth_index":"one","provider":"codex","status":"error","disabled":false,"unavailable":true,"status_message":"unauthorized","cooldowns":[]}]}"#) { supervisor, _, _ in
            let readiness = await supervisor.readiness()
            let failure = try #require(readiness.unavailability(for: .codexSubscription))
            #expect(failure.category == .authentication)
            #expect(failure.disposition == .permanent)
            #expect(failure.message == "Your session has ended.")
            #expect(failure.activityAdvice.contains("Sign in"))
        }
    }

    @Test func aRemovedAccountCannotRemainSignedInThroughTheHelpersMemory() async throws {
        try await withSupervisor(script: "idle", credentials: #"{"files":[{"name":"codex-fixture.json","provider":"codex","source":"memory","status":"active","disabled":false,"unavailable":false}]}"#) { supervisor, _, _ in
            #expect(await supervisor.readiness().unavailability(for: .codexSubscription) == nil)
            try await supervisor.signOut(.codexSubscription)
            let failure = try #require(await supervisor.readiness().unavailability(for: .codexSubscription))
            #expect(failure.category == .authentication)
            #expect(failure.disposition == .permanent)
        }
    }

    @Test(arguments: [BrainProvider.codexSubscription, .claudeSubscription], [false, true])
    func unusableSavedAccountsKeepSignOutAdviceInActivity(provider: BrainProvider, multiple: Bool) async throws {
        guard case .localProxy(let identity, _, _) = provider.descriptor.access else {
            Issue.record("expected a subscription provider")
            return
        }
        let names = ["\(identity)-fixture.json"] + (multiple ? ["\(identity)-extra.json"] : [])
        let files = names.map { name in
            ["name": name, "provider": identity, "status": multiple ? "active" : "disabled",
             "disabled": !multiple, "unavailable": false] as [String: Any]
        }
        let credentials = String(decoding: try JSONSerialization.data(withJSONObject: ["files": files]), as: UTF8.self)
        try await withSupervisor(script: "idle", credentials: credentials) { supervisor, _, _ in
            for name in names {
                try Data("{}".utf8).write(to: supervisor.authDirectory.appendingPathComponent(name))
            }
            let failure = try #require(await supervisor.readiness().unavailability(for: provider))
            #expect(failure.stage == .process)
            #expect(failure.category == .configuration)
            #expect(failure.disposition == .permanent)
            #expect(failure.activityAdvice
                == "; open Settings → Connections, press Sign out for it, then sign in again")
            #expect(failure.activitySentence.contains(failure.message))
            let connection = SubscriptionConnectionState(
                provider: provider, savedAccountCount: names.count, health: .unavailable(failure))
            #expect(connection.buttons == [.init(.signOut)])
            #expect(!connection.detail.contains("Sign out"))
            #expect(!connection.detail.contains("Settings"))
        }
    }

    @Test(arguments: [
        #"{"name":"codex-fixture.json","provider":"codex","status":"error","disabled":false,"unavailable":true,"status_message":"invalid grant (retrying)","cooldowns":[]}"#,
        #"{"name":"codex-fixture.json","provider":"codex","status":"error","disabled":false,"unavailable":true,"status_message":"rate limited","cooldowns":[{"scope":"credential","reason":"quota","remaining_seconds":60}]}"#,
        #"{"name":"codex-fixture.json","provider":"codex"}"#,
    ])
    func uncertainHealthDoesNotDeclareTheAccountSignedOut(credential: String) async throws {
        try await withSupervisor(script: "idle", credentials: "{\"files\":[\(credential)]}") { supervisor, _, _ in
            let failure = try #require(await supervisor.readiness().unavailability(for: .codexSubscription))
            #expect(failure.category != .authentication)
            #expect(failure.disposition == .temporary)
            #expect(!failure.message.contains("Try again"))
            #expect(!failure.message.contains("Settings"))
        }
    }

    @Test(arguments: [false, true])
    func onlyAnExpiredRenewableCredentialIsRefreshedWhenStarting(rejectRefresh: Bool) async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: "idle"), home: home,
            launcher: TestCommandOwnership.makeLauncher())
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let starting = Task { await supervisor.ensureRunning() }
        let stub = try ModelListStub(port: try await configuredPort(supervisor), respond: { request in
            let refreshed = calls.withLock { requests in
                requests.append(request)
                return requests.contains { $0.hasPrefix("POST ") }
            }
            if request.hasPrefix("POST ") { return (rejectRefresh ? 500 : 200, #"{"auth":{"Metadata":{"access_token":"must-not-be-decoded"}}}"#) }
            if request.contains("/v8/management/credentials") {
                let status = !refreshed ? "token expired" : rejectRefresh ? "unauthorized (refresh token invalid)" : ""
                return (200, "{\"files\":[{\"name\":\"codex-fixture.json\",\"auth_index\":\"one\",\"provider\":\"codex\",\"status\":\"\(refreshed && !rejectRefresh ? "active" : "error")\",\"disabled\":false,\"unavailable\":\(refreshed && !rejectRefresh ? "false" : "true"),\"status_message\":\"\(status)\",\"cooldowns\":[]}]}")
            }
            return (200, Self.openAIModels)
        })
        _ = await starting.value
        try Data("{}".utf8).write(to: supervisor.authDirectory.appendingPathComponent("codex-fixture.json"))
        let passive = await supervisor.readiness()
        #expect(passive.unavailability(for: .codexSubscription)?.disposition == .temporary)
        #expect(calls.withLock { !$0.contains { $0.hasPrefix("POST ") } })
        let prepared = await supervisor.readiness(refreshing: [.codexSubscription])
        if rejectRefresh {
            #expect(prepared.unavailability(for: .codexSubscription)?.category == .authentication)
            #expect(prepared.unavailability(for: .codexSubscription)?.disposition == .permanent)
        } else {
            #expect(prepared.unavailability(for: .codexSubscription) == nil)
        }
        #expect(calls.withLock { $0.filter { $0.hasPrefix("POST ") }.count } == 1)
        _ = await supervisor.readiness(refreshing: [.codexSubscription])
        #expect(calls.withLock { $0.filter { $0.hasPrefix("POST ") }.count } == 1)
        await supervisor.stop()
        stub.stop()
    }

    @Test func failedHealthEndpointKeepsTheLiveHelperAndReportsUncertainty() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: "idle"), home: home,
            launcher: TestCommandOwnership.makeLauncher())
        let starting = Task { await supervisor.ensureRunning() }
        let stub = try ModelListStub(port: try await configuredPort(supervisor), respond: { request in
            request.contains("/v8/management/credentials") ? (503, "unavailable") : (200, Self.openAIModels)
        })
        let running = await starting.value
        let readiness = await supervisor.readiness(refreshing: [.codexSubscription])
        #expect(readiness.unavailability(for: .codexSubscription)?.disposition == .temporary)
        #expect(readiness.unavailability(for: .codexSubscription)?.message
                == "The sign-in service couldn't determine credential health.")
        #expect(await supervisor.state == running)
        await supervisor.stop()
        stub.stop()
    }

    @Test func stoppingDuringCredentialHealthDoesNotStartARefresh() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let stopping = home.appendingPathComponent("stopping")
        let ready = home.appendingPathComponent("ready")
        let exit = home.appendingPathComponent("exit")
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: """
                dir="$(dirname "$0")"
                trap ': > "$dir/stopping"' TERM
                : > "$dir/ready"
                wait_for "$dir/exit"
                """), home: home, launcher: TestCommandOwnership.makeLauncher())
        let held = OSAllocatedUnfairLock(initialState: false)
        let posts = OSAllocatedUnfairLock(initialState: 0)
        let release = DispatchSemaphore(value: 0)
        let starting = Task { await supervisor.ensureRunning() }
        let stub = try ModelListStub(port: try await configuredPort(supervisor), respond: { request in
            if request.hasPrefix("POST ") {
                posts.withLock { $0 += 1 }
                return (200, "{}")
            }
            if request.contains("/v8/management/credentials") {
                let shouldHold = held.withLock { value in
                    guard !value else { return false }
                    value = true
                    return true
                }
                if shouldHold { _ = release.wait(timeout: .now() + 5) }
                return (200, #"{"files":[{"name":"codex-fixture.json","auth_index":"one","provider":"codex","status":"error","disabled":false,"unavailable":true,"status_message":"token expired","cooldowns":[]}]}"#)
            }
            return (200, Self.openAIModels)
        })
        defer {
            release.signal()
            _ = FileManager.default.createFile(atPath: exit.path, contents: nil)
            stub.stop()
        }
        _ = await starting.value
        #expect(await eventually { FileManager.default.fileExists(atPath: ready.path) })
        try Data("{}".utf8).write(to: supervisor.authDirectory.appendingPathComponent("codex-fixture.json"))
        let probe = Task { await supervisor.readiness(refreshing: [.codexSubscription]) }
        #expect(await eventually { held.withLock { $0 } })
        let stop = Task { await supervisor.stop() }
        #expect(await eventually { FileManager.default.fileExists(atPath: stopping.path) })
        release.signal()

        #expect(await probe.value == .superseded)
        #expect(posts.withLock { $0 } == 0)

        try Data().write(to: exit)
        await stop.value
    }

    @Test func aSignOutSupersedesAnInFlightCredentialAnswer() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: "idle"), home: home,
            launcher: TestCommandOwnership.makeLauncher())
        let held = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let starting = Task { await supervisor.ensureRunning() }
        let stub = try ModelListStub(port: try await configuredPort(supervisor), respond: { request in
            if request.contains("/v8/management/credentials") {
                held.withLock { $0 = true }
                _ = release.wait(timeout: .now() + 5)
                return (200, #"{"files":[]}"#)
            }
            return (200, Self.openAIModels)
        })
        _ = await starting.value
        let probe = Task { await supervisor.readiness() }
        #expect(await eventually { held.withLock { $0 } })
        try await supervisor.signOut(.codexSubscription)
        release.signal()
        #expect(await probe.value == .superseded)
        await supervisor.stop()
        stub.stop()
    }

    @Test func aHelperThatExitsBeforeAnsweringFailsTheStart() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: "exit 3"), home: home,
            launcher: TestCommandOwnership.makeLauncher())

        #expect(await supervisor.ensureRunning() == .failed(reason: "stopped with status 3 while starting"))
        let unavailable = await supervisor.readiness().unavailability(for: .claudeSubscription)
        #expect(unavailable?.category == .unavailable)
        #expect(unavailable?.stage == .process)
        #expect(unavailable?.message.hasPrefix("the sign-in service ") == true)
    }

    /// Whether the exit reaches the supervisor before or after the probe's answer is a race:
    /// before, the start fails; after, the helper was running and the crash path restarts it.
    /// Either way the start must end rather than stay `.starting` with nothing running.
    @Test func aHelperThatExitsDuringTheProbeEndsTheStart() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let pidURL = home.appendingPathComponent("pid")
        let exitURL = home.appendingPathComponent("exit")
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: """
                dir="$(dirname "$0")"
                [ -e "$dir/pid" ] && idle
                echo $$ > "$dir/pid.partial"
                mv "$dir/pid.partial" "$dir/pid"
                wait_for "$dir/exit"
                """),
            home: home, clock: ImmediateClock(), launcher: TestCommandOwnership.makeLauncher())
        let starting = Task { await supervisor.ensureRunning() }
        let stub = try ModelListStub(
            port: try await configuredPort(supervisor), body: Self.openAIModels
        ) {
            guard !FileManager.default.fileExists(atPath: exitURL.path) else { return }
            let deadline = Date().addingTimeInterval(20)
            var pid: Int32?
            while pid == nil, Date() < deadline {
                pid = (try? String(contentsOf: pidURL, encoding: .utf8))
                    .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if pid == nil { Thread.sleep(forTimeInterval: 0.01) }
            }
            FileManager.default.createFile(atPath: exitURL.path, contents: nil)
            while let pid, processExists(pid), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            // Lets the exit reach the supervisor first, the order that used to leave it stuck.
            Thread.sleep(forTimeInterval: 0.2)
        }

        let started = await starting.value
        switch started {
        case .failed(let reason):
            #expect(reason == "stopped with status 0 while starting")
        case .running:
            #expect(await eventually { await supervisor.state == started })
        case .stopped, .starting:
            Issue.record("the start ended \(started)")
        }
        #expect(await supervisor.state != .starting)
        await supervisor.stop()
        stub.stop()
    }

    @Test func aBuildWithoutTheHelperFailsWithoutLaunching() async {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(executable: nil, home: home,
            launcher: TestCommandOwnership.makeLauncher())
        #expect(await supervisor.ensureRunning() == .failed(reason: "is missing from this build"))
    }

    /// The supervisor gives up at the fourth stop within its window. Each helper exits only once the
    /// test has seen it answer: a helper that exits mid-probe can fail its start instead of
    /// crashing, so a fixed lifetime flakes on a slow runner.
    @Test func aHelperThatKeepsStoppingRestartsThenGivesUp() async throws {
        try await withSupervisor(
            script: """
                dir="$(dirname "$0")"
                echo launched >> "$dir/launches"
                life=$(grep -c . "$dir/launches")
                wait_for "$dir/release-$life"
                """,
            clock: ImmediateClock()
        ) { supervisor, first, home async throws in
            guard case .running(let endpoint) = first else {
                Issue.record("expected the first start to answer, got \(first)")
                return
            }
            let launches = home.appendingPathComponent("launches")
            @Sendable func launchCount() -> Int {
                ((try? String(contentsOf: launches, encoding: .utf8)) ?? "").split(separator: "\n").count
            }
            for life in 1...4 {
                // Count first: once this launch is recorded, `.running` can only be its own.
                #expect(await eventually {
                    guard launchCount() == life else { return false }
                    return await supervisor.state == .running(endpoint)
                })
                FileManager.default.createFile(
                    atPath: home.appendingPathComponent("release-\(life)").path, contents: nil)
            }
            #expect(await eventually { await supervisor.state == .failed(reason: "keeps stopping") })
            #expect(launchCount() == 4)
            #expect(try await configuredPort(supervisor) == endpoint.baseURL.port)
            #expect(try String(contentsOf: supervisor.configURL, encoding: .utf8)
                .contains("  - \"\(endpoint.key)\""))
        }
    }

    @Test func stopTerminatesTheHelper() async throws {
        try await withSupervisor(script: """
            echo $$ > "$(dirname "$0")/pid.partial"
            mv "$(dirname "$0")/pid.partial" "$(dirname "$0")/pid"
            idle
            """) { supervisor, state, home in
            guard case .running = state else {
                Issue.record("expected the helper to be running, got \(state)")
                return
            }
            let text = await contents(of: home.appendingPathComponent("pid")) ?? ""
            let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(processExists(pid))

            await supervisor.stop()

            #expect(await supervisor.state == .stopped)
            #expect(await eventually { !processExists(pid) })
            #expect(!FileManager.default.fileExists(atPath: supervisor.configURL.path))
        }
    }

    @Test func terminateNowEndsEveryRunningSignIn() async throws {
        try await withSupervisor(script: """
            case "$1" in
            -codex-login|-claude-login)
                echo $$ > "$(dirname "$0")/login$1.partial"
                mv "$(dirname "$0")/login$1.partial" "$(dirname "$0")/login$1"
                idle
                ;;
            esac
            idle
            """) { supervisor, state, home in
            guard case .running = state else {
                Issue.record("expected the helper to be running, got \(state)")
                return
            }
            let signIn = try #require(await supervisor.makeSignIn())
            let codex = Task { for await _ in signIn.run(.codexSubscription) {} }
            let claude = Task { for await _ in signIn.run(.claudeSubscription) {} }
            defer {
                codex.cancel()
                claude.cancel()
            }
            var running: [Int32] = []
            for name in ["login-codex-login", "login-claude-login"] {
                let text = await contents(of: home.appendingPathComponent(name)) ?? ""
                running.append(try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))))
            }
            let logins = running
            #expect(logins.count == 2)

            supervisor.terminateNow()

            #expect(await eventually { logins.allSatisfy { !processExists($0) } })
        }
    }

    @Test func aSilentHelperIsReplacedOnTheSameEndpoint() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(
            executable: try proxyStubExecutable(in: home, script: """
                echo $$ > "$(dirname "$0")/pid.partial"
                mv "$(dirname "$0")/pid.partial" "$(dirname "$0")/pid"
                idle
                """),
            home: home, clock: ImmediateClock(), launcher: TestCommandOwnership.makeLauncher())
        let starting = Task { await supervisor.ensureRunning() }
        let port = try await configuredPort(supervisor)
        var stub: ModelListStub? = try ModelListStub(port: port, body: Self.openAIModels)
        guard case .running(let endpoint) = await starting.value else {
            Issue.record("expected the helper to answer its first probe")
            return
        }
        let text = await contents(of: home.appendingPathComponent("pid")) ?? ""
        let silentPID = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))

        stub?.stop()
        let silent = await supervisor.readiness()
        guard case .unavailable(let reason) = silent else {
            Issue.record("expected a silent helper to be unavailable, got \(silent)")
            return
        }
        #expect(reason == "stopped answering")
        #expect(await eventually { !processExists(silentPID) })

        stub = try ModelListStub(port: port, body: Self.openAIModels)
        let recovered = await supervisor.readiness()
        guard case .ready(let replacement, _, _, _) = recovered else {
            Issue.record("expected a replacement helper, got \(recovered)")
            return
        }
        #expect(replacement.baseURL == endpoint.baseURL)
        #expect(replacement.key == endpoint.key)
        await supervisor.stop()
        stub?.stop()
    }

    /// The third-party helper reads database, object-store and proxy variables that could move a
    /// credential off this Mac or reroute pinned traffic.
    @Test func theHelperInheritsOnlyTheAllowlistedEnvironment() async throws {
        setenv("JARVIS_PROXY_ENV_PROBE", "leaked", 1)
        defer { unsetenv("JARVIS_PROXY_ENV_PROBE") }
        try await withSupervisor(script: """
            /usr/bin/env > "$(dirname "$0")/environment.partial"
            mv "$(dirname "$0")/environment.partial" "$(dirname "$0")/environment"
            idle
            """) { supervisor, state, home in
            guard case .running = state else {
                Issue.record("expected the helper to be running, got \(state)")
                return
            }
            let dump = await contents(of: home.appendingPathComponent("environment")) ?? ""
            let names = Set(dump.split(separator: "\n").compactMap {
                $0.split(separator: "=").first.map(String.init)
            })
            #expect(!names.contains("JARVIS_PROXY_ENV_PROBE"))
            #expect(names.contains("PATH"))
            #expect(names.contains("HOME"))
        }
    }

    @Test func aCancelledProbeLeavesTheHelperRunning() async throws {
        try await withSupervisor(script: """
            echo $$ > "$(dirname "$0")/pid.partial"
            mv "$(dirname "$0")/pid.partial" "$(dirname "$0")/pid"
            idle
            """) { supervisor, state, home in
            guard case .running = state else {
                Issue.record("expected the helper to be running, got \(state)")
                return
            }
            let text = await contents(of: home.appendingPathComponent("pid")) ?? ""
            let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))

            let probe = Task { await supervisor.readiness() }
            probe.cancel()
            _ = await probe.value

            #expect(processExists(pid))
            let after = await supervisor.state
            guard case .running = after else {
                Issue.record("expected the helper to stay running, got \(after)")
                return
            }
        }
    }

    @Test func signOutRemovesOnlyThatSubscriptionsCredentials() async throws {
        let home = tmp()
        defer { try? FileManager.default.removeItem(at: home) }
        let supervisor = LocalProxySupervisor(executable: nil, home: home,
            launcher: TestCommandOwnership.makeLauncher())
        try FileManager.default.createDirectory(at: supervisor.authDirectory, withIntermediateDirectories: true)
        for name in ["claude-1-a@example.com.json", "codex-2-a@example.com-plus.json"] {
            FileManager.default.createFile(
                atPath: supervisor.authDirectory.appendingPathComponent(name).path, contents: Data("{}".utf8))
        }

        try await supervisor.signOut(.claudeSubscription)

        #expect(supervisor.accountFiles(for: .claudeSubscription).isEmpty)
        #expect(supervisor.accountFiles(for: .codexSubscription).count == 1)
    }
}
