import Foundation
import JarvisCore
@testable import JarvisSession
import Synchronization
import Testing
@testable import JarvisServer

@Suite struct PostedAudioSourceTests {
    /// What reached the transcribers: the stream and the time of every chunk.
    private final class Deliveries: Sendable {
        let all = Mutex<[(stream: String, time: TimeInterval)]>([])
        var microphone: [TimeInterval] { all.withLock { $0.filter { $0.stream == "me" }.map(\.time) } }
        var system: [TimeInterval] { all.withLock { $0.filter { $0.stream == "them" }.map(\.time) } }
    }

    private let deliveries = Deliveries()
    private let audio: PostedAudioSource
    private let chunk = [Int16](repeating: 100, count: 4_800)

    init() throws {
        audio = PostedAudioSource(format: .pcm16Mono24k, silenceDuration: nil, delivery: AudioDelivery(
            onMicCaptured: { _, _, _ in }, onSystemCaptured: { _, _, _ in },
            onMicClean: { [deliveries] _, _, time in deliveries.all.withLock { $0.append(("me", time)) } },
            onSystem: { [deliveries] _, _, time in deliveries.all.withLock { $0.append(("them", time)) } },
            onMicSpeechEvent: { _, _ in }, onSystemSpeechEvent: { _, _ in }))
        try #require(audio.start() == nil)
    }

    @Test func theMicrophoneWaitsForWhatTheSpeakersPlayed() async {
        await audio.receive(chunk, at: 100, from: .microphone)
        #expect(deliveries.microphone.isEmpty)

        await audio.receive(chunk, at: 100, from: .system)
        #expect(deliveries.system == [100])
        #expect(deliveries.microphone.isEmpty, "the echo may still be on its way")

        await audio.receive(chunk, at: 100.1, from: .system)
        #expect(deliveries.microphone == [100])
    }

    @Test func theMicrophoneGoesOnWithoutSpeakers() async {
        for index in 0..<6 { await audio.receive(chunk, at: 100 + Double(index) * 0.1, from: .microphone) }
        #expect(!deliveries.microphone.isEmpty)
        #expect(deliveries.microphone.first == 100)
    }

    @Test func nothingArrivesAfterStop() async {
        audio.stop()
        await audio.receive(chunk, at: 100, from: .system)
        #expect(deliveries.system.isEmpty)
    }
}
