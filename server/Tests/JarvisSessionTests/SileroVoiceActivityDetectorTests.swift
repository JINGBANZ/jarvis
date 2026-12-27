import Foundation
import Testing
@testable import JarvisSession

struct SileroVoiceActivityDetectorTests {
    /// The upstream ONNX model's scores for the same audio, 32 ms apart.
    private static let upstream = [
        0.0017, 0.0069, 0.0089, 0.0079, 0.0059, 0.0060, 0.0059, 0.0803, 0.7390, 0.6978, 0.5998,
        0.4666, 0.1593, 0.1077, 0.0872, 0.0669, 0.0494, 0.1329, 0.0429, 0.0486, 0.0215, 0.0165,
        0.0215, 0.0279, 0.2120, 0.1393, 0.1474, 0.0841, 0.0503, 0.0457, 0.0639, 0.0471,
    ]

    @Test func scoresMatchTheUpstreamModel() throws {
        let detector = try #require(SileroVoiceActivityDetector())
        let audio = [Int16](repeating: 0, count: 4_000) + Self.vowel
        // Uneven deliveries, as captures make them.
        var scores: [Double] = []
        for start in stride(from: 0, to: audio.count, by: 700) {
            scores += detector.classify(Array(audio[start..<min(start + 700, audio.count)])).map(\.probability)
        }
        #expect(scores.count == audio.count / 512)
        for (score, expected) in zip(scores, Self.upstream) {
            #expect(abs(score - expected) < 0.002)
        }
    }

    @Test func resetForgetsEarlierAudio() throws {
        let detector = try #require(SileroVoiceActivityDetector())
        let first = detector.classify(Self.vowel).map(\.probability)
        #expect(detector.classify(Self.vowel).map(\.probability) != first)
        detector.reset()
        #expect(detector.classify(Self.vowel).map(\.probability) == first)
    }

    /// One second at 16 kHz: 120 Hz harmonics shaped by three formants, swelling four times.
    private static let vowel: [Int16] = {
        let formants = [(700.0, 90.0), (1_220, 110), (2_600, 160)]
        let harmonics = (1...30).map { harmonic -> (frequency: Double, gain: Double) in
            let frequency = 120 * Double(harmonic)
            let gain = formants.reduce(0) { $0 + 1 / (1 + pow((frequency - $1.0) / $1.1, 2)) }
            return (frequency, gain / Double(harmonic).squareRoot())
        }
        return (0..<16_000).map { index in
            let time = Double(index) / 16_000
            let wave = harmonics.reduce(0) { $0 + $1.gain * sin(2 * .pi * $1.frequency * time) }
            return Int16(3_000 * (0.6 - 0.4 * cos(8 * .pi * time)) * wave)
        }
    }()
}
