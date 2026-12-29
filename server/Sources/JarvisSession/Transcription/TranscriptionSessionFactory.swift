import Foundation
import JarvisCore

public enum TranscriptionSessionFactory {
    public static func make(
        configuration: TranscriptionConfiguration,
        apiKey: String,
        appleSpeechLocale: Locale?,
        speaker: Speaker,
        transcript: RollingTranscript,
        clock: Clock,
        sessionStart: TimeInterval,
        config: Config,
        microphoneProximity: @escaping @Sendable () -> MicProximity = InputDeviceProximity.current,
        networkStatus: @escaping @Sendable () -> String,
        activity: (any ActivityEventRecording)? = nil,
        benchmark: TranscriptionBenchmarkInstrumentation? = nil
    ) -> any TranscriptionSession {
        switch configuration.provider {
        case .openAI:
            RealtimeTranscriber(
                apiKey: apiKey,
                model: configuration.openAIModel,
                expectedLanguages: configuration.languageExpectation.languages,
                vocabularyKeywords: configuration.openAIVocabularyKeywords,
                speaker: speaker,
                transcript: transcript,
                clock: clock,
                sessionStart: sessionStart,
                silenceTimeout: config.silenceTimeoutSeconds,
                silenceMaxInterval: config.silenceMaxIntervalSeconds,
                silenceIdleCutoff: speaker == .me
                    ? config.silenceIdleCutoffSeconds
                    : .infinity,
                silenceDurationMs: config.vadSilenceDurationMs,
                noiseReduction: config.audioNoiseReduction,
                microphoneProximity: microphoneProximity,
                transcriptBatchingWindow: config.transcriptBatchingWindowSeconds,
                maxBufferedAudioSeconds: config.maxBufferedAudioSeconds,
                readyTimeout: config.realtimeReadyTimeoutSeconds,
                pingInterval: config.realtimePingIntervalSeconds,
                pongTimeout: config.realtimePongTimeoutSeconds,
                networkStatus: networkStatus,
                activity: activity,
                benchmark: benchmark)
        case .appleSpeech:
            // Preparation already succeeded. On older SDKs `prepare` rejects the start before this.
            #if compiler(>=6.2) && canImport(FoundationModels) && canImport(Speech) && !JARVIS_FORCE_APPLE_SPEECH_FALLBACK
            if #available(macOS 26.0, *), let appleSpeechLocale {
                AppleSpeechTranscriber(
                    locale: appleSpeechLocale,
                    speaker: speaker,
                    transcript: transcript,
                    clock: clock,
                    sessionStart: sessionStart,
                    silenceTimeout: config.silenceTimeoutSeconds,
                    silenceMaxInterval: config.silenceMaxIntervalSeconds,
                    silenceIdleCutoff: speaker == .me
                        ? config.silenceIdleCutoffSeconds
                        : .infinity,
                    transcriptBatchingWindow: config.transcriptBatchingWindowSeconds,
                    maxBufferedAudioSeconds: config.maxBufferedAudioSeconds,
                    activity: activity,
                    benchmark: benchmark)
            } else {
                preconditionFailure("Apple Speech must be prepared before constructing its session")
            }
            #else
            preconditionFailure("Apple Speech is unavailable in this build")
            #endif
        case .gemini:
            GeminiLiveTranscriber(
                apiKey: apiKey,
                model: configuration.geminiModel,
                expectedLanguages: configuration.languageExpectation.languages,
                vocabularyKeywords: configuration.geminiVocabularyKeywords,
                mode: configuration.geminiMode,
                audioFormat: configuration.provider.audioFormat,
                speaker: speaker,
                transcript: transcript,
                clock: clock,
                sessionStart: sessionStart,
                silenceTimeout: config.silenceTimeoutSeconds,
                silenceMaxInterval: config.silenceMaxIntervalSeconds,
                silenceIdleCutoff: speaker == .me
                    ? config.silenceIdleCutoffSeconds
                    : .infinity,
                transcriptBatchingWindow: config.transcriptBatchingWindowSeconds,
                maxBufferedAudioSeconds: config.maxBufferedAudioSeconds,
                readyTimeout: config.realtimeReadyTimeoutSeconds,
                pingInterval: config.realtimePingIntervalSeconds,
                pongTimeout: config.realtimePongTimeoutSeconds,
                networkStatus: networkStatus,
                activity: activity,
                benchmark: benchmark)
        case .deepgram:
            DeepgramLiveTranscriber(
                apiKey: apiKey,
                model: configuration.deepgramModel,
                expectedLanguages: configuration.deepgramExpectedLanguages,
                audioFormat: configuration.provider.audioFormat,
                speaker: speaker,
                transcript: transcript,
                clock: clock,
                sessionStart: sessionStart,
                silenceTimeout: config.silenceTimeoutSeconds,
                silenceMaxInterval: config.silenceMaxIntervalSeconds,
                silenceIdleCutoff: speaker == .me
                    ? config.silenceIdleCutoffSeconds
                    : .infinity,
                transcriptBatchingWindow: config.transcriptBatchingWindowSeconds,
                maxBufferedAudioSeconds: config.maxBufferedAudioSeconds,
                readyTimeout: config.realtimeReadyTimeoutSeconds,
                pingInterval: config.realtimePingIntervalSeconds,
                pongTimeout: config.realtimePongTimeoutSeconds,
                networkStatus: networkStatus,
                activity: activity)
        }
    }
}
