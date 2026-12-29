import Foundation
import Testing
@testable import JarvisSession

struct ResamplerTests {
    @Test(arguments: [(24_000.0, 1_000.0, true), (24_000, 9_000, true), (24_000, 15_000, false),
                      (16_000, 6_000, true), (16_000, 9_000, false)])
    func keepsWhatTheNewRateCanHold(rate: Double, frequency: Double, kept: Bool) throws {
        let resampler = try #require(Resampler(fromHz: 48_000, toHz: rate))
        let tone = (0..<48_000).map { Int16(10_000 * sin(2 * .pi * frequency * Double($0) / 48_000)) }
        // Deliveries that don't divide evenly must not lose or repeat a sample.
        let output = stride(from: 0, to: tone.count, by: 457).flatMap {
            resampler.convert(Array(tone[$0..<min($0 + 457, tone.count)]))
        }
        #expect(abs(output.count - Int(rate)) < 100)
        let settled = output.dropFirst(500).dropLast(100)
        let level = (settled.reduce(0) { $0 + Double($1) * Double($1) } / Double(settled.count)).squareRoot() / 7_071
        #expect(kept ? abs(level - 1) < 0.02 : level < 0.01)
    }
}
