#if !canImport(AVFoundation)
import Foundation

/// Frontends send 48 kHz, so every conversion divides the rate by a whole number: a low-pass filter,
/// then every `step`th sample.
///
/// Stateful: filter history carries across calls, so use one instance per audio stream.
public final class Resampler {
    private let step: Int
    private let filter: [Float]
    private var history: [Float]

    public init?(fromHz: Double, toHz: Double) {
        let step = Int((fromHz / toHz).rounded())
        guard step >= 1, toHz * Double(step) == fromHz else { return nil }
        self.step = step
        // Cut off at 90% of the output's bandwidth, with a Hamming window over 32 output samples.
        let cutoff = 0.9 / Double(step)
        let half = step == 1 ? 0 : 16 * step
        let taps = (-half...half).map { tap -> Double in
            guard tap != 0 else { return cutoff }
            let phase = Double.pi * Double(tap)
            return sin(cutoff * phase) / phase * (0.54 + 0.46 * cos(phase / Double(half)))
        }
        let gain = taps.reduce(0, +)
        filter = taps.map { Float($0 / gain) }
        history = [Float](repeating: 0, count: filter.count - 1)
    }

    public func convert(_ input: [Int16]) -> [Int16] {
        history += input.lazy.map(Float.init)
        var output: [Int16] = []
        output.reserveCapacity(input.count / step + 1)
        var start = 0
        history.withUnsafeBufferPointer { samples in
            filter.withUnsafeBufferPointer { filter in
                while start + filter.count <= samples.count {
                    var sum: Float = 0
                    for tap in 0..<filter.count { sum += filter[tap] * samples[start + tap] }
                    output.append(Int16(max(-32_768, min(32_767, sum.rounded()))))
                    start += step
                }
            }
        }
        history.removeFirst(min(start, history.count))
        return output
    }

    public func reset() {
        history = [Float](repeating: 0, count: filter.count - 1)
    }
}
#endif
