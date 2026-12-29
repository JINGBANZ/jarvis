#if canImport(CoreML)
import CoreML

/// Silero's network, threading its (2, 1, 128) LSTM state from call to call.
final class SileroModel {
    private struct MissingOutput: Error {}

    private static let stateCount = 2 * 1 * 128

    private let model: MLModel
    private let audioInput: MLMultiArray
    private let stateInput: MLMultiArray

    init(contentsOf url: URL, windowSamples: Int) throws {
        let configuration = MLModelConfiguration()
        // CPU only: measured fastest to load, ~0.1 ms per frame, and free of ANE dispatch variance.
        configuration.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: url, configuration: configuration)
        audioInput = try MLMultiArray(shape: [1, NSNumber(value: windowSamples)], dataType: .float32)
        stateInput = try MLMultiArray(shape: [2, 1, 128], dataType: .float32)
        reset()
    }

    func reset() {
        stateInput.dataPointer.bindMemory(to: Float.self, capacity: Self.stateCount)
            .update(repeating: 0, count: Self.stateCount)
    }

    func probability(of window: [Float]) throws -> Double {
        window.withUnsafeBufferPointer { source in
            audioInput.dataPointer.bindMemory(to: Float.self, capacity: source.count)
                .update(from: source.baseAddress!, count: source.count)
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "audio_input": MLFeatureValue(multiArray: audioInput),
            "state_in": MLFeatureValue(multiArray: stateInput),
        ]))
        guard let probability = output.featureValue(for: "prob")?.multiArrayValue,
              let nextState = output.featureValue(for: "state_out")?.multiArrayValue else {
            throw MissingOutput()
        }
        stateInput.dataPointer.bindMemory(to: Float.self, capacity: Self.stateCount)
            .update(from: nextState.dataPointer.bindMemory(to: Float.self, capacity: Self.stateCount),
                    count: Self.stateCount)
        return probability[0].doubleValue
    }
}
#endif
