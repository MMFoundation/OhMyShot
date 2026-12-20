import Foundation
import MLX
@testable import OMSVLM
import Testing

// The MLX library override is process-wide.
@Suite(.serialized)
struct InferenceWeightsTests {
    private typealias Failure = InferenceWeights.Failure

    private var configuration: PaddleOCRVLConfiguration {
        .init(hiddenSize: 1024, intermediateSize: 3072, layers: 4, heads: 16, keyValueHeads: 2, headDimensions: 128,
              rmsNormEpsilon: 1e-5, vocabularySize: 103424, ropeTheta: 10_000, ropeScaling: .init(mropeSection: [16, 24, 24]),
              imageToken: 100295, visionStartToken: 101305, endToken: 2, quantization: .init(groupSize: 64, bits: 8),
              vision: .init(hiddenSize: 1152, intermediateSize: 4304, layers: 2, heads: 16, channels: 3, imageSize: 384,
                            patchSize: 14, layerNormEpsilon: 1e-6, mergeSize: 2))
    }

    @Test func rejectInvalidGeometryBeforeBindingModelWeights() throws {
        try configuration.validate()
        let corruptions: [(inout PaddleOCRVLConfiguration) -> Void] = [
            { $0.keyValueHeads = 0 }, { $0.vision.heads = 0 }, { $0.headDimensions = .max },
            { $0.ropeScaling.mropeSection = [16, 24] }, { $0.ropeScaling.mropeSection = [-1, 1, 64] },
            { $0.vision.imageSize = Int(Int32.max) }, { $0.vision.mergeSize = 0 }, { $0.vision.patchSize = 16 },
            { $0.rmsNormEpsilon = .nan }, { $0.imageToken = $0.vocabularySize }, { $0.endToken = -1 },
        ]
        for corrupt in corruptions {
            var config = configuration
            corrupt(&config)
            #expect(throws: Failure.invalidConfiguration) { try config.validate() }
        }
    }

    @Test func missingWeightsFailWithTheNameOfTheTensor() throws {
        var weights = InferenceWeights([:], quantization: nil)
        #expect(throws: Failure.missing("head.weight")) {
            _ = try weights.matrix("head", input: 32, output: 4, bias: false)
        }
        try weights.verifyComplete()
    }

    @Test func missingOrCorruptKernelsFailBeforeStartingMLX() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: (any Error).self) { try PaddleOCRVLReader.prepareMetalLibrary(at: file) }
        let data = try (Data("wrong header".utf8) as NSData).compressed(using: .lzma)
        try data.write(to: file)
        #expect(throws: (any Error).self) { try PaddleOCRVLReader.prepareMetalLibrary(at: file) }
        #expect(GPU.metallib == nil)
    }

    // MLX's macOS allocator opens Metal even for CPU arrays. SwiftPM alone cannot compile these kernels.
    private static let archive = ProcessInfo.processInfo.environment["OMS_TEST_METALLIB"]
    @Test(.enabled(if: archive != nil))
    func packedAndDenseMatricesUseTheOriginalWeights() throws {
        let file = try #require(Self.archive)
        try PaddleOCRVLReader.prepareMetalLibrary(at: URL(filePath: file))
        #expect(GPU.metallib == nil)
        let packedValues = [
            "packed.weight": MLXArray([UInt32](repeating: 0, count: 8), [2, 4]),
            "packed.scales": MLXArray([Float(1), 2], [2, 1]),
            "packed.biases": MLXArray([Float(3), 4], [2, 1]),
        ]
        var weights = InferenceWeights(packedValues.merging([
            "dense.weight": MLXArray([Float(1), 2, 3, 4], [2, 2]),
            "dense.bias": MLXArray([Float(4), 5]),
        ]) { first, _ in first }, quantization: .init(groupSize: 32, bits: 4))
        let dense = try weights.matrix("dense", input: 2, output: 2)
        #expect(dense.affine == nil)
        #expect(dense(MLXArray([Float(1), 2], [1, 2])).asArray(Float.self) == [9, 16])
        let packed = try weights.matrix("packed", input: 32, output: 2, bias: false)
        #expect(packed.affine?.settings.bits == 4)
        #expect(packed.affine?.settings.groupSize == 32)
        #expect(packed.bias == nil)
        #expect(packed(MLXArray([Float](repeating: 1, count: 32), [1, 32])).asArray(Float.self) == [96, 128])
        let rows = packed.embeddings(MLXArray([Int32(1), 0]))
        #expect(rows.asArray(Float.self) == [Float](repeating: 4, count: 32) + [Float](repeating: 3, count: 32))
        try weights.verifyComplete()

        for bad in [PaddleOCRVLConfiguration.Quantization(groupSize: 0, bits: 4), .init(groupSize: 32, bits: 9),
                    .init(groupSize: 64, bits: 4), .init(groupSize: 32, bits: 4, mode: "mxfp4")] {
            var invalid = InferenceWeights(packedValues, quantization: bad)
            #expect(throws: Failure.invalidQuantization("packed")) {
                _ = try invalid.matrix("packed", input: 32, output: 2, bias: false)
            }
        }
        var badShape = InferenceWeights(packedValues, quantization: .init(groupSize: 32, bits: 4))
        #expect(throws: Failure.invalidShape("packed.weight")) {
            _ = try badShape.matrix("packed", input: 64, output: 2, bias: false)
        }
        #expect(throws: Failure.unexpected("packed.biases")) { try badShape.verifyComplete() }
    }
}
