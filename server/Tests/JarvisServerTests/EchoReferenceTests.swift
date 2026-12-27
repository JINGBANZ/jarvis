import Testing
@testable import JarvisServer

@Suite struct EchoReferenceTests {
    /// Ten milliseconds of samples that count up from `first`.
    private func chunk(from first: Int) -> [Int16] { (first..<first + 480).map { Int16($0) } }

    @Test func givesTheAudioOfTheSameMoment() {
        var reference = EchoReference()
        for index in 0..<4 { reference.append(chunk(from: index * 480), at: 100 + Double(index) * 0.01) }

        #expect(reference.take(480, at: 100) == chunk(from: 0))
        #expect(reference.take(480, at: 100.01) == chunk(from: 480))
        #expect(reference.reaches(100.04) && !reference.reaches(100.05))
    }

    @Test func jitterInTheTimesMovesNothing() {
        var reference = EchoReference()
        for index in 0..<6 { reference.append(chunk(from: index * 480), at: 100 + Double(index) * 0.01) }

        for (index, jitter) in [0.0, 0.008, -0.011, 0.02, -0.004].enumerated() {
            #expect(reference.take(480, at: 100 + Double(index) * 0.01 + jitter) == chunk(from: index * 480))
        }
    }

    @Test func aRealGapIsFilledWithSilence() {
        var reference = EchoReference()
        reference.append(chunk(from: 1), at: 100)
        reference.append(chunk(from: 1), at: 100.21)

        #expect(reference.take(480, at: 100) == chunk(from: 1))
        #expect(reference.take(480, at: 100.1).allSatisfy { $0 == 0 })
        #expect(reference.take(480, at: 100.21) == chunk(from: 1))
    }

    @Test func missingAudioIsSilence() {
        var reference = EchoReference()
        #expect(reference.take(480, at: 100) == [Int16](repeating: 0, count: 480))

        reference.append(chunk(from: 1), at: 100.2)
        #expect(reference.take(480, at: 100).allSatisfy { $0 == 0 })
        #expect(reference.take(480, at: 100.2) == chunk(from: 1))
    }

    @Test func aDeviceThatComesBackLaterStartsOver() {
        var reference = EchoReference()
        reference.append(chunk(from: 1), at: 100)
        reference.append(chunk(from: 7), at: 130)
        #expect(reference.take(480, at: 130) == chunk(from: 7))
    }
}
