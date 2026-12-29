import Foundation
import JarvisCore

/// The streaming contract mirrors upstream's `OnnxWrapper`: 512-sample chunks, each prefixed with
/// the previous window's last 64 samples, with (2, 1, 128) LSTM state threaded call to call.
final class SileroVoiceActivityDetector {
    static let frameDuration: TimeInterval = Double(chunkSamples) / Double(sampleRate)
    static let sampleRate = 16_000

    private static let chunkSamples = 512
    private static let contextSamples = 64

    private let model: SileroModel
    private var pending: [Float] = []
    private var context = [Float](repeating: 0, count: contextSamples)

    convenience init?() {
        guard let url = JarvisResourceBundle.session.url(forResource: "SileroVAD.mlmodelc") else {
            jlog("Jarvis VAD: SileroVAD.mlmodelc missing from the resources")
            return nil
        }
        self.init(modelURL: url)
    }

    init?(modelURL url: URL) {
        do {
            model = try SileroModel(contentsOf: url, windowSamples: Self.contextSamples + Self.chunkSamples)
        } catch {
            jlog("Jarvis VAD: could not load SileroVAD.mlmodelc (\(error))")
            return nil
        }
    }

    struct Frame {
        let probability: Double
        /// In 16 kHz samples from the first sample passed to `classify`. Usually negative, because
        /// a frame often begins in audio carried over from an earlier call.
        let startOffsetSamples: Int
    }

    /// Leftover samples stay buffered for the next call.
    func classify(_ pcm16: [Int16]) -> [Frame] {
        guard !pcm16.isEmpty else { return [] }
        let carried = pending.count
        pending.reserveCapacity(carried + pcm16.count)
        for sample in pcm16 {
            pending.append(Float(sample) / 32_768)
        }

        var frames: [Frame] = []
        var consumed = 0
        while pending.count - consumed >= Self.chunkSamples {
            let chunk = pending[consumed..<(consumed + Self.chunkSamples)]
            let offset = consumed - carried
            consumed += Self.chunkSamples
            // Score a failed prediction as silence, not a dropped frame: dropping it would leave an
            // open turn that never ends, while silence closes it normally.
            frames.append(Frame(
                probability: predict(chunk: chunk) ?? 0, startOffsetSamples: offset))
        }
        if consumed > 0 { pending.removeFirst(consumed) }
        return frames
    }

    func reset() {
        pending.removeAll(keepingCapacity: true)
        resetModelContinuity()
    }

    /// Context and LSTM state must describe the same point in the audio, so reset them together.
    private func resetModelContinuity() {
        context = [Float](repeating: 0, count: Self.contextSamples)
        model.reset()
    }

    private func predict(chunk: ArraySlice<Float>) -> Double? {
        let window = context + chunk
        context = Array(window.suffix(Self.contextSamples))
        do {
            return try model.probability(of: window)
        } catch {
            return failed("\(error)")
        }
    }

    /// `context` already advanced past the chunk the model never consumed, so reset to keep the
    /// window and LSTM state paired. Silero reconverges within a few frames.
    private func failed(_ detail: String) -> Double? {
        reportPredictionFailure(detail)
        resetModelContinuity()
        return nil
    }

    private var reportedPredictionFailure = false

    /// One line per detector: a failing model would otherwise log per frame, 31 times a second.
    private func reportPredictionFailure(_ detail: String) {
        guard !reportedPredictionFailure else { return }
        reportedPredictionFailure = true
        jlog("Jarvis VAD: Silero prediction failed (\(detail))")
    }
}
