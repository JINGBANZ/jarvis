#if !canImport(CoreML)
import Foundation

/// Silero's network without Core ML, on the same weights: a short-time Fourier transform, four
/// convolutions, and an LSTM whose state carries from call to call. `model.mil` in the compiled
/// model is the reference for every shape and offset here.
final class SileroModel {
    private struct Truncated: Error {}

    private static let hop = 128
    private static let fourierSamples = 256
    private static let bins = 129
    private static let units = 128

    private let fourierBasis: [Float]
    private let encoder: [Convolution]
    private let inputGates: [Float]
    private let hiddenGates: [Float]
    private let gateBias: [Float]
    private let decoder: [Float]
    private let decoderBias: Float = -0x1.3fcb46p-1

    private var hidden = [Float](repeating: 0, count: units)
    private var cell = [Float](repeating: 0, count: units)

    init(contentsOf url: URL, windowSamples: Int) throws {
        let file = try Data(contentsOf: url.appendingPathComponent("weights/weight.bin"))
        func floats(at offset: Int, _ count: Int) throws -> [Float] {
            let end = offset + count * MemoryLayout<Float>.stride
            guard file.count >= end else { throw Truncated() }
            return file[offset..<end].withUnsafeBytes { bytes in
                (0..<count).map { bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
            }
        }
        fourierBasis = try floats(at: 446_656, 2 * Self.bins * Self.fourierSamples)
        encoder = [
            Convolution(weight: try floats(at: 248_448, 128 * 129 * 3), bias: try floats(at: 247_872, 128),
                        channels: 129, stride: 1),
            Convolution(weight: try floats(at: 149_504, 64 * 128 * 3), bias: try floats(at: 149_184, 64),
                        channels: 128, stride: 2),
            Convolution(weight: try floats(at: 99_968, 64 * 64 * 3), bias: try floats(at: 99_648, 64),
                        channels: 64, stride: 2),
            Convolution(weight: try floats(at: 1_280, 128 * 64 * 3), bias: try floats(at: 704, 128),
                        channels: 64, stride: 1),
        ]
        inputGates = try floats(at: 715_136, 4 * Self.units * Self.units)
        hiddenGates = try floats(at: 979_456, 4 * Self.units * Self.units)
        let biases = try [710_912, 713_024, 977_344].map { try floats(at: $0, 4 * Self.units) }
        gateBias = (0..<4 * Self.units).map { biases[0][$0] + biases[1][$0] + biases[2][$0] }
        decoder = try floats(at: 128, Self.units)
    }

    func reset() {
        hidden = [Float](repeating: 0, count: Self.units)
        cell = hidden
    }

    func probability(of window: [Float]) throws -> Double {
        advance(encoder.reduce(magnitudes(of: window)) { $1.apply(to: $0) })
        let score = dot(decoder, 0, hidden.map { max(0, $0) }) + decoderBias
        return Double(sigmoid(score))
    }

    /// One row per frequency bin, one column per hop.
    private func magnitudes(of window: [Float]) -> [Float] {
        let reflected = window + window.dropLast().suffix(Self.fourierSamples / 4).reversed()
        let frames = (reflected.count - Self.fourierSamples) / Self.hop + 1
        var result = [Float](repeating: 0, count: Self.bins * frames)
        for frame in 0..<frames {
            let samples = Array(reflected[(frame * Self.hop)...].prefix(Self.fourierSamples))
            for bin in 0..<Self.bins {
                let real = dot(fourierBasis, bin, samples)
                let imaginary = dot(fourierBasis, Self.bins + bin, samples)
                result[bin * frames + frame] = (real * real + imaginary * imaginary).squareRoot()
            }
        }
        return result
    }

    private func advance(_ input: [Float]) {
        let gates = gateBias.indices.map {
            dot(inputGates, $0, input) + dot(hiddenGates, $0, hidden) + gateBias[$0]
        }
        for unit in 0..<Self.units {
            let write = sigmoid(gates[unit])
            let keep = sigmoid(gates[Self.units + unit])
            let candidate = tanh(gates[2 * Self.units + unit])
            let show = sigmoid(gates[3 * Self.units + unit])
            cell[unit] = keep * cell[unit] + write * candidate
            hidden[unit] = show * tanh(cell[unit])
        }
    }

    /// Kernel 3, one sample of zero padding on each side, then ReLU.
    private struct Convolution {
        let weight: [Float]
        let bias: [Float]
        let channels: Int
        let stride: Int

        func apply(to input: [Float]) -> [Float] {
            let columns = input.count / channels
            let frames = (columns - 1) / stride + 1
            var result = [Float](repeating: 0, count: bias.count * frames)
            var window = [Float](repeating: 0, count: channels * 3)
            for frame in 0..<frames {
                for channel in 0..<channels {
                    for tap in 0..<3 {
                        let column = frame * stride + tap - 1
                        window[channel * 3 + tap] =
                            column >= 0 && column < columns ? input[channel * columns + column] : 0
                    }
                }
                for output in bias.indices {
                    result[output * frames + frame] = max(0, dot(weight, output, window) + bias[output])
                }
            }
            return result
        }
    }
}

/// Row `row` of `matrix`, as wide as `vector`, times `vector`.
private func dot(_ matrix: [Float], _ row: Int, _ vector: [Float]) -> Float {
    let count = vector.count
    precondition(matrix.count >= (row + 1) * count)
    return matrix.withUnsafeBytes { matrix in
        vector.withUnsafeBytes { vector in
            let start = row * count * 4
            var sum = SIMD8<Float>.zero
            var index = 0
            while index + 8 <= count {
                sum += matrix.loadUnaligned(fromByteOffset: start + index * 4, as: SIMD8<Float>.self)
                    * vector.loadUnaligned(fromByteOffset: index * 4, as: SIMD8<Float>.self)
                index += 8
            }
            var total = sum.sum()
            while index < count {
                total += matrix.loadUnaligned(fromByteOffset: start + index * 4, as: Float.self)
                    * vector.loadUnaligned(fromByteOffset: index * 4, as: Float.self)
                index += 1
            }
            return total
        }
    }
}

private func sigmoid(_ value: Float) -> Float { 1 / (1 + exp(-value)) }
#endif
