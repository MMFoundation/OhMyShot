import MLX

/// The reader only runs inference. Bind the converted tensors in place, including
/// affine matrices already quantized by the pack builder. No training state,
/// dictionary reflection, initializer tensors or re-quantization are required.
struct InferenceWeights {
    enum Failure: Error, Equatable {
        case missing(String)
        case unexpected(String)
        case invalidShape(String)
        case invalidQuantization(String)
        case invalidConfiguration
    }

    private var remaining: [String: MLXArray]
    private let quantization: PaddleOCRVLConfiguration.Quantization?

    init(_ arrays: [String: MLXArray], quantization: PaddleOCRVLConfiguration.Quantization?) {
        remaining = arrays
        self.quantization = quantization
    }

    mutating func tensor(_ key: String, _ shape: [Int], packed: Bool = false) throws -> MLXArray {
        guard let value = remaining.removeValue(forKey: key) else { throw Failure.missing(key) }
        guard value.shape == shape else { throw Failure.invalidShape(key) }
        guard packed ? value.dtype == .uint32 : [.bfloat16, .float16, .float32].contains(value.dtype)
        else { throw Failure.invalidQuantization(key) }
        return value
    }

    /// Some projections stay dense even in a quantized model. The scale tensor,
    /// not the model-wide settings, identifies which matrices use packed values.
    mutating func matrix(_ key: String, input: Int, output: Int, bias: Bool = true) throws -> InferenceMatrix {
        let offset = bias ? try tensor("\(key).bias", [output]) : nil
        guard remaining["\(key).scales"] != nil else {
            let weight = try tensor("\(key).weight", [output, input])
            return InferenceMatrix(weight: weight, bias: offset, affine: nil)
        }
        guard let q = quantization, q.mode == nil || q.mode == "affine", [32, 64, 128].contains(q.groupSize),
              [2, 3, 4, 5, 6, 8].contains(q.bits), input.isMultiple(of: q.groupSize),
              input <= Int.max / q.bits else { throw Failure.invalidQuantization(key) }
        let shape = [output, input / q.groupSize]
        let weight = try tensor("\(key).weight", [output, input * q.bits / 32], packed: true)
        let scales = try tensor("\(key).scales", shape)
        let biases = try tensor("\(key).biases", shape)
        guard scales.dtype == biases.dtype else { throw Failure.invalidQuantization(key) }
        return InferenceMatrix(weight: weight, bias: offset, affine: .init(scales: scales, biases: biases, settings: q))
    }

    func verifyComplete() throws {
        if let key = remaining.keys.min() { throw Failure.unexpected(key) }
    }
}

struct InferenceMatrix {
    struct Affine {
        let scales: MLXArray
        let biases: MLXArray
        let settings: PaddleOCRVLConfiguration.Quantization
    }
    let weight: MLXArray
    let bias: MLXArray?
    let affine: Affine?

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        if let q = affine {
            let y = quantizedMM(x, weight, scales: q.scales, biases: q.biases, transpose: true,
                                groupSize: q.settings.groupSize, bits: q.settings.bits, mode: .affine)
            if let bias { return y + bias }
            return y
        }
        if let bias { return addMM(bias, x, weight.T) }
        return matmul(x, weight.T)
    }

    /// Gather only requested rows before dequantizing the vocabulary.
    func embeddings(_ indices: MLXArray) -> MLXArray {
        guard let q = affine else { return weight[indices] }
        let rows = indices.flattened()
        return dequantized(weight[rows], scales: q.scales[rows], biases: q.biases[rows],
                           groupSize: q.settings.groupSize, bits: q.settings.bits, mode: .affine)
            .reshaped(indices.shape + [-1])
    }
}

struct VisionLayerNorm {
    let scale: MLXArray
    let bias: MLXArray
    let epsilon: Float

    init(_ weights: inout InferenceWeights, _ name: String, dimensions: Int, epsilon: Float = 1e-6) throws {
        scale = try weights.tensor("\(name).weight", [dimensions])
        bias = try weights.tensor("\(name).bias", [dimensions])
        self.epsilon = epsilon
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        MLXFast.layerNorm(x, weight: scale, bias: bias, eps: epsilon)
    }
}

struct TextRMSNorm {
    let scale: MLXArray
    let epsilon: Float

    init(_ weights: inout InferenceWeights, _ name: String, configuration: PaddleOCRVLConfiguration) throws {
        scale = try weights.tensor("\(name).weight", [configuration.hiddenSize])
        epsilon = configuration.rmsNormEpsilon
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        MLXFast.rmsNorm(x, weight: scale, eps: epsilon)
    }
}
