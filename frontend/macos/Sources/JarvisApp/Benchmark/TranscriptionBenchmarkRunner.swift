import Foundation
import JarvisProcess
import JarvisCore
import JarvisSession

@MainActor
final class TranscriptionBenchmarkRunner {
    enum Failure: Error, CustomStringConvertible {
        case apiKeyUnavailable(TranscriptionProvider)
        case appleSpeechUnavailable(String)
        case missingFixture(String)
        case benchmarkAborted
        case transportInterruptionUnavailable
        case acceptanceFailed(String)

        var description: String {
            switch self {
            case .apiKeyUnavailable(let provider):
                "\(provider.displayName) API key unavailable in the owner-only key file or environment"
            case .appleSpeechUnavailable(let detail): "Apple Speech unavailable: \(detail)"
            case .missingFixture(let id): "Missing benchmark fixture \(id)"
            case .benchmarkAborted: "Transcription benchmark aborted"
            case .transportInterruptionUnavailable:
                "Could not interrupt the active transcription transport"
            case .acceptanceFailed(let detail): "Benchmark acceptance failed: \(detail)"
            }
        }
    }

    let options: TranscriptionBenchmarkOptions
    let clock = SystemClock()
    let relay = TranscriptionBenchmarkSessionRelay()
    let player = SyntheticAudioPlayer()
    let networkDiagnostics = NetworkPathDiagnostics()
    let secrets = ChainedSecretStore([FileSecretStore(), EnvSecretStore()])

    func apiKey(for provider: TranscriptionProvider) -> String? {
        provider.ownCredential.flatMap { secrets.apiKey(for: $0) }
    }
    var preparedAppleLocales: [String: Locale] = [:]
    var appleLocaleFailures: [String: String] = [:]

    var abortMarker: URL {
        options.outputDirectory.appendingPathComponent("abort")
    }

    var isAbortRequested: Bool {
        FileManager.default.fileExists(atPath: abortMarker.path)
    }

    private let launcher: any ProcessLaunching

    init(options: TranscriptionBenchmarkOptions, launcher: any ProcessLaunching) {
        self.launcher = launcher
        self.options = options
    }

    func run() async throws {
        try TranscriptionBenchmarkFiles.prepareOutputDirectory(options.outputDirectory)
        try TranscriptionBenchmarkRunStore(
            base: options.outputDirectory.deletingLastPathComponent(),
            current: options.outputDirectory
        ).pruneToMostRecent(TranscriptionBenchmark.retainedRunCount)
        // `scripts/transcription-benchmark.sh` reads this run's jarvis-debug.log on failure. Close
        // on both exits so the health marker never claims an unfinished close.
        let evidence = FileSessionAudit(directory: options.outputDirectory)
        JarvisLog.attach(to: evidence)
        do {
            try await runInstrumented()
        } catch {
            _ = await evidence.close()
            JarvisLog.detach()
            throw error
        }
        _ = await evidence.close()
        JarvisLog.detach()
    }

    private func runInstrumented() async throws {
        networkDiagnostics.start()
        TranscriptionBenchmarkFiles.writeProgress(
            phase: "preparing-synthetic-fixtures", to: options.outputDirectory)

        let fixtures = try SyntheticSpeechFixtures(outputDirectory: options.outputDirectory,
            launcher: launcher)
        do {
            try await run(fixtures: fixtures)
        } catch {
            let runFailure = error
            do {
                try fixtures.removeGeneratedAudio()
            } catch {
                jlog("Jarvis benchmark: run failed with \(runFailure); fixture cleanup also failed: "
                     + "\(error)")
                throw error
            }
            throw runFailure
        }
        try fixtures.removeGeneratedAudio()
        TranscriptionBenchmarkFiles.writeProgress(
            phase: "complete", detail: "summary.json", to: options.outputDirectory)
        jlog("Jarvis benchmark: complete (\(options.outputDirectory.path)/summary.json)")
    }

    private func run(fixtures: SyntheticSpeechFixtures) async throws {
        guard let first = TranscriptionBenchmark.phrases.first else {
            throw Failure.missingFixture("first")
        }
        try player.prepare(try fixtures.fixture(for: first).fileURL)

        let summary: TranscriptionBenchmark.Summary
        switch options.mode {
        case .standard, .languages:
            summary = try await runStandard(fixtures: fixtures)
        case .reconnect:
            summary = await runReconnect(fixtures: fixtures)
        case .turns:
            summary = try await runTurns(fixtures: fixtures)
        }
        try TranscriptionBenchmarkFiles.write(
            summary.encodedJSON(),
            named: "summary.json",
            to: options.outputDirectory)
        try validate(summary)
    }

    func startCapture(for target: TranscriptionTarget) throws -> SystemAudioBenchmarkCapture {
        let capture = SystemAudioBenchmarkCapture(audioFormat: target.provider.audioFormat) {
            [relay] data, sequence, samples, timestamp, events in
            relay.enqueue(data, sequence: sequence, samples: samples,
                capturedAt: timestamp, speechEvents: events)
        }
        try capture.start()
        return capture
    }

    private var requiredProviders: Set<TranscriptionProvider> {
        var providers = Set(TranscriptionProvider.allCases.filter { $0.ownCredential != nil })
        if #available(macOS 26.0, *) {
            providers.insert(.appleSpeech)
        }
        return providers
    }

    private func validate(_ summary: TranscriptionBenchmark.Summary) throws {
        switch options.mode {
        case .standard, .languages:
            let incompleteArms = TranscriptionBenchmark.standardAcceptanceFailureArmIDs(
                in: summary,
                expectedRepetitions: options.repetitions,
                requiredProviders: requiredProviders)
            guard incompleteArms.isEmpty else {
                throw Failure.acceptanceFailed(
                    "incomplete standard arms: \(incompleteArms.joined(separator: ", "))")
            }
        case .reconnect:
            var failedModels = summary.reconnect.filter { !$0.passed }.map { $0.model.rawValue }
            if summary.reconnect.count != OpenAITranscriptionModel.allCases.count {
                failedModels.append("missing-model-results")
            }
            guard summary.reconnect.count == OpenAITranscriptionModel.allCases.count,
                  failedModels.isEmpty else {
                throw Failure.acceptanceFailed(
                    "reconnect criteria not met: \(failedModels.joined(separator: ", "))")
            }
        case .turns:
            let required = requiredProviders
            var failedArms = summary.turns
                .filter { required.contains($0.provider) && !$0.passed }
                .map(\.armID)
            failedArms += TranscriptionBenchmark.turnArms
                .filter { arm in
                    required.contains(arm.provider)
                        && !summary.turns.contains { $0.armID == arm.id }
                }
                .map(\.id)
            guard failedArms.isEmpty else {
                throw Failure.acceptanceFailed(
                    "turns criteria not met: \(failedArms.sorted().joined(separator: ", "))")
            }
        }
    }

    /// Shared by the standard and turns matrices, which both need the selected locale's model ready
    /// before capture starts.
    func prepareAppleLocale(_ identifier: String) async throws -> Locale {
        if let locale = preparedAppleLocales[identifier] { return locale }
        if let failure = appleLocaleFailures[identifier] {
            throw Failure.appleSpeechUnavailable(failure)
        }
        guard #available(macOS 26.0, *) else {
            let detail = "requires macOS 26 or later"
            appleLocaleFailures[identifier] = detail
            throw Failure.appleSpeechUnavailable(detail)
        }
        do {
            let locale = try await TranscriptionBenchmarkAbortMonitor.run(
                marker: abortMarker
            ) {
                try await AppleSpeechModelPreparation.prepare(
                    localeIdentifier: identifier)
            }
            preparedAppleLocales[identifier] = locale
            return locale
        } catch TranscriptionBenchmarkAbortMonitor.Failure.aborted {
            throw Failure.benchmarkAborted
        } catch {
            let detail = String(describing: error)
            appleLocaleFailures[identifier] = detail
            throw Failure.appleSpeechUnavailable(detail)
        }
    }

    func makeSession(
        arm: TranscriptionBenchmark.Arm,
        appleLocale: Locale?,
        recorder: TranscriptionBenchmarkEventRecorder,
        transportControl: TranscriptionBenchmarkTransportControl? = nil
    ) -> any TranscriptionSession {
        let configuration = arm.target.configuration(
            expectedLanguages: arm.languageProfile?.expectedLanguages ?? [])
        // Keep production ping/pong timing: faster probes can add a second fault during replay.
        let config = Config(
            silenceTimeoutSeconds: 120,
            silenceMaxIntervalSeconds: 960,
            silenceIdleCutoffSeconds: 1_800,
            historyCompactionTokenThreshold: 10_000,
            vadSilenceDurationMs: 1_000,
            audioNoiseReduction: .off,
            transcriptBatchingWindowSeconds: 0,
            maxBufferedAudioSeconds: 120,
            realtimeReadyTimeoutSeconds: 15)
        let sessionStart = clock.now()
        let session = TranscriptionSessionFactory.make(
            configuration: configuration,
            apiKey: apiKey(for: arm.provider) ?? "",
            appleSpeechLocale: appleLocale,
            speaker: .them,
            transcript: RollingTranscript(),
            clock: clock,
            sessionStart: sessionStart,
            config: config,
            networkStatus: { [networkDiagnostics] in
                networkDiagnostics.currentSummary
            },
            benchmark: .init(
                observer: recorder,
                transportControl: transportControl))
        session.onConnectionStateChange = { [recorder] in recorder.record($0) }
        session.onTerminalFailure = { [recorder] in recorder.record($0) }
        return session
    }
}
