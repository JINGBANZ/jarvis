import Foundation
import JarvisCore
import JarvisSession

/// One stream's way to its transcriber: resampled, numbered, and marked where speech starts and ends.
final class AudioLane {
    private let resampler: Resampler
    private let turnDetector: LocalTurnDetector?
    private let sampleRate: Double
    private let onCaptured: @Sendable (UInt64, Int, TimeInterval) -> Void
    private let onAudio: @Sendable (Data, UInt64, TimeInterval) -> Void
    private let onSpeechEvent: @Sendable (LocalSpeechEvent, UInt64) -> Void
    private var sequence = AudioCaptureSequence()

    init?(
        format: TranscriptionAudioFormat, silenceDuration: TimeInterval?,
        onCaptured: @escaping @Sendable (UInt64, Int, TimeInterval) -> Void,
        onAudio: @escaping @Sendable (Data, UInt64, TimeInterval) -> Void,
        onSpeechEvent: @escaping @Sendable (LocalSpeechEvent, UInt64) -> Void
    ) {
        guard let resampler = Resampler(fromHz: EchoReference.sampleRate, toHz: Double(format.sampleRate)) else {
            return nil
        }
        turnDetector = silenceDuration.flatMap {
            LocalTurnDetector(inputSampleRate: EchoReference.sampleRate, trailingSilenceDuration: $0)
        }
        // A session that relies on detected turns would otherwise listen forever and commit nothing.
        if silenceDuration != nil, turnDetector == nil { return nil }
        self.resampler = resampler
        self.sampleRate = Double(format.sampleRate)
        self.onCaptured = onCaptured
        self.onAudio = onAudio
        self.onSpeechEvent = onSpeechEvent
    }

    func deliver(_ samples: [Int16], at time: TimeInterval) {
        let resampled = resampler.convert(samples)
        guard !resampled.isEmpty else { return }
        let number = sequence.next()
        onCaptured(number, resampled.count, time)
        onAudio(resampled.withUnsafeBufferPointer { Data(buffer: $0) }, number, time)
        let end = time + Double(resampled.count) / sampleRate
        for event in turnDetector?.speechEvents(from: samples, capturedAt: time) ?? [] {
            switch event {
            case .started(let start): onSpeechEvent(.started(at: start), number)
            case .ended(let start, let stop, _):
                onSpeechEvent(.ended(startedAt: start, endedAt: stop, commitAt: end), number)
            }
        }
    }

    /// The device was reopened, so the next chunk doesn't continue the last one.
    func splice() {
        sequence.markDiscontinuity()
        turnDetector?.resetStreamContinuity()
    }
}
