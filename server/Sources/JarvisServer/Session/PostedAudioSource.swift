import Foundation
import JarvisCore
import JarvisSession

/// The audio a frontend posts, with the speakers' echo removed from the microphone.
///
/// `@unchecked Sendable`: `queue` confines the mutable state, and the callbacks are set before `start()`.
final class PostedAudioSource: AudioSource, @unchecked Sendable {
    enum Stream: String { case microphone = "me", system = "them" }

    private struct Chunk {
        let samples: [Int16]
        let time: TimeInterval
        var end: TimeInterval { time + Double(samples.count) / EchoReference.sampleRate }
    }

    /// The canceller needs the reference slightly before its echo, whatever the time stamps' jitter.
    private static let lead: TimeInterval = 0.04
    /// How long microphone audio waits for the system audio of the same moment.
    private static let patience: TimeInterval = 0.3

    var onUnavailable: (@Sendable (String) -> Void)?
    var onRecoveryStateChange: (@Sendable (Bool) -> Void)?

    private let queue = DispatchQueue(label: "jarvis.audio", qos: .userInitiated)
    private let microphone: AudioLane?
    private let system: AudioLane?
    private let echoCanceller = WebRTCEchoCanceller()
    private var reference = EchoReference()
    private var waiting: [Chunk] = []
    private var isStopped = false

    init(format: TranscriptionAudioFormat, silenceDuration: TimeInterval?, delivery: AudioDelivery) {
        microphone = AudioLane(
            format: format, silenceDuration: silenceDuration, onCaptured: delivery.onMicCaptured,
            onAudio: delivery.onMicClean, onSpeechEvent: delivery.onMicSpeechEvent)
        system = AudioLane(
            format: format, silenceDuration: silenceDuration, onCaptured: delivery.onSystemCaptured,
            onAudio: delivery.onSystem, onSpeechEvent: delivery.onSystemSpeechEvent)
    }

    func start() -> String? {
        microphone != nil && system != nil && echoCanceller != nil
            ? nil : "Couldn't prepare the audio for transcription."
    }

    func stop() {
        queue.sync { isStopped = true }
    }

    /// Returns once the chunk is handled, which paces the frontend.
    func receive(_ samples: [Int16], at time: TimeInterval, from stream: Stream) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                defer { done.resume() }
                guard !isStopped, !samples.isEmpty else { return }
                switch stream {
                case .system:
                    reference.append(samples, at: time)
                    system?.deliver(samples, at: time)
                case .microphone:
                    waiting.append(Chunk(samples: samples, time: time))
                }
                cleanMicrophone()
            }
        }
    }

    func setRecovering(_ recovering: Bool) {
        if !recovering {
            queue.async { [self] in
                microphone?.splice()
                system?.splice()
            }
        }
        onRecoveryStateChange?(recovering)
    }

    private func cleanMicrophone() {
        guard let echoCanceller, let newest = waiting.last?.end else { return }
        while let chunk = waiting.first,
              reference.reaches(chunk.end + Self.lead) || newest - chunk.time > Self.patience {
            waiting.removeFirst()
            echoCanceller.processReverse(reference.take(chunk.samples.count, at: chunk.time + Self.lead))
            microphone?.deliver(echoCanceller.process(chunk.samples), at: chunk.time)
        }
    }
}
