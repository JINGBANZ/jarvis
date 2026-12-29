import Foundation

/// System audio waiting for the microphone audio captured at the same moment.
///
/// Both streams are matched by count, not by their time stamps: the stamps jitter with the
/// frontend's scheduling, and a canceller fed a jumping reference never settles. Only a mismatch
/// longer than `tolerance` moves the match.
struct EchoReference {
    static let sampleRate = 48_000.0
    private static let tolerance: TimeInterval = 0.03
    private static let longestGap: TimeInterval = 1

    private var samples: [Int16] = []
    /// When `samples` begins.
    private var start: TimeInterval = 0

    private var end: TimeInterval { start + Double(samples.count) / Self.sampleRate }

    func reaches(_ time: TimeInterval) -> Bool { end >= time }

    mutating func append(_ chunk: [Int16], at time: TimeInterval) {
        let gap = time - end
        if samples.isEmpty || gap < -Self.longestGap || gap > Self.longestGap {
            samples = chunk
            start = time
            return
        }
        if gap > 0.1 { samples += [Int16](repeating: 0, count: Int(gap * Self.sampleRate)) }
        samples += chunk
        // Follows the two devices' clocks drifting apart without following the jitter.
        if abs(gap) <= 0.1 { start += gap * 0.05 }
    }

    /// Exactly `count` samples from `time` on, with silence for whatever is missing.
    mutating func take(_ count: Int, at time: TimeInterval) -> [Int16] {
        let offset = Int((time - start) * Self.sampleRate)
        var taken: [Int16] = []
        if abs(offset) > Int(Self.tolerance * Self.sampleRate) {
            if offset > 0 {
                drop(offset)
            } else {
                taken = [Int16](repeating: 0, count: min(count, -offset))
            }
        }
        let available = samples.prefix(count - taken.count)
        taken += available
        drop(available.count)
        return taken + [Int16](repeating: 0, count: count - taken.count)
    }

    private mutating func drop(_ count: Int) {
        let count = min(count, samples.count)
        samples.removeFirst(count)
        start += Double(count) / Self.sampleRate
    }
}
