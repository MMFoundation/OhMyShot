import MLX

// PaddleOCR-VL's language model (ERNIE-4.5-0.3B: grouped-query attention, SwiGLU, RMS norms) with the rotary
// positions of Qwen2-VL's kind, as mlx-vlm 0.7.4 has it (models/paddleocr_vl/language.py): each position has a time,
// a row, and a column, and the head's frequencies are shared out among the three (16, 24, 24 of 64). Text has the
// same number in all three; the picture's embeddings have their row and column.

/// The keys and values every step so far, grown 256 positions at a time, as MLX's own cache is.
final class KeyValueCache {
    private var keys: MLXArray?
    private var values: MLXArray?
    private(set) var offset = 0
    private let step = 256

    func update(keys newKeys: MLXArray, values newValues: MLXArray) -> (MLXArray, MLXArray) {
        let count = newKeys.dim(2)
        if keys == nil || offset + count > keys!.dim(2) {
            let grown = ((offset + count + step - 1) / step) * step
            func larger(_ old: MLXArray?, like new: MLXArray) -> MLXArray {
                let shape = [new.dim(0), new.dim(1), grown, new.dim(3)]
                let fresh = MLXArray.zeros(shape, dtype: new.dtype)
                guard let old else { return fresh }
                fresh[0..., 0..., ..<offset, 0...] = old[0..., 0..., ..<offset, 0...]
                return fresh
            }
            keys = larger(keys, like: newKeys)
            values = larger(values, like: newValues)
        }
        keys![0..., 0..., offset..<(offset + count), 0...] = newKeys
        values![0..., 0..., offset..<(offset + count), 0...] = newValues
        offset += count
        return (keys![0..., 0..., ..<offset, 0...], values![0..., 0..., ..<offset, 0...])
    }
}

struct TextAttention {
    let queryProjection: InferenceMatrix
    let keyProjection: InferenceMatrix
    let valueProjection: InferenceMatrix
    let outProjection: InferenceMatrix
    let heads: Int
    let keyValueHeads: Int
    let headDimensions: Int
    let scale: Float

    init(_ config: PaddleOCRVLConfiguration, weights: inout InferenceWeights, key: String) throws {
        heads = config.heads
        keyValueHeads = config.keyValueHeads
        headDimensions = config.headDimensions
        scale = 1 / Float(headDimensions).squareRoot()
        let dimensions = config.hiddenSize
        queryProjection = try weights.matrix("\(key).q_proj", input: dimensions, output: heads * headDimensions, bias: false)
        keyProjection = try weights.matrix("\(key).k_proj", input: dimensions, output: keyValueHeads * headDimensions, bias: false)
        valueProjection = try weights.matrix("\(key).v_proj", input: dimensions, output: keyValueHeads * headDimensions, bias: false)
        outProjection = try weights.matrix("\(key).o_proj", input: heads * headDimensions, output: dimensions, bias: false)
    }

    /// `cos`, `sin`: [1, 1, length, head dimensions] in the model's type.
    func callAsFunction(_ x: MLXArray, cos: MLXArray, sin: MLXArray, cache: KeyValueCache) -> MLXArray {
        let (batch, length) = (x.dim(0), x.dim(1))
        var queries = queryProjection(x).reshaped(batch, length, heads, headDimensions).transposed(0, 2, 1, 3)
        var keys = keyProjection(x).reshaped(batch, length, keyValueHeads, headDimensions).transposed(0, 2, 1, 3)
        let values = valueProjection(x).reshaped(batch, length, keyValueHeads, headDimensions).transposed(0, 2, 1, 3)
        queries = rotated(queries, cos: cos, sin: sin)
        keys = rotated(keys, cos: cos, sin: sin)
        let (allKeys, allValues) = cache.update(keys: keys, values: values)
        let output = MLXFast.scaledDotProductAttention(
            queries: queries, keys: allKeys, values: allValues, scale: scale, mask: length > 1 ? .causal : .none)
        return outProjection(output.transposed(0, 2, 1, 3).reshaped(batch, length, -1))
    }
}

private let silu: @Sendable (MLXArray) -> MLXArray = compile(shapeless: true) { x in
    x * sigmoid(x)
}

struct TextMLP {
    let gate: InferenceMatrix
    let up: InferenceMatrix
    let down: InferenceMatrix

    init(dimensions: Int, hidden: Int, weights: inout InferenceWeights, key: String) throws {
        gate = try weights.matrix("\(key).gate_proj", input: dimensions, output: hidden, bias: false)
        up = try weights.matrix("\(key).up_proj", input: dimensions, output: hidden, bias: false)
        down = try weights.matrix("\(key).down_proj", input: hidden, output: dimensions, bias: false)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        down(silu(gate(x)) * up(x))
    }
}

struct TextLayer {
    let attention: TextAttention
    let mlp: TextMLP
    let inputNorm: TextRMSNorm
    let postAttentionNorm: TextRMSNorm

    init(_ config: PaddleOCRVLConfiguration, weights: inout InferenceWeights, index: Int) throws {
        let key = "language_model.model.layers.\(index)"
        attention = try TextAttention(config, weights: &weights, key: "\(key).self_attn")
        mlp = try TextMLP(dimensions: config.hiddenSize, hidden: config.intermediateSize, weights: &weights, key: "\(key).mlp")
        inputNorm = try TextRMSNorm(&weights, "\(key).input_layernorm", configuration: config)
        postAttentionNorm = try TextRMSNorm(&weights, "\(key).post_attention_layernorm", configuration: config)
    }

    func callAsFunction(_ x: MLXArray, cos: MLXArray, sin: MLXArray, cache: KeyValueCache) -> MLXArray {
        let h = x + attention(inputNorm(x), cos: cos, sin: sin, cache: cache)
        return h + mlp(postAttentionNorm(h))
    }
}

struct TextModel {
    let embedTokens: InferenceMatrix
    let layers: [TextLayer]
    let norm: TextRMSNorm

    init(_ config: PaddleOCRVLConfiguration, weights: inout InferenceWeights) throws {
        embedTokens = try weights.matrix("language_model.model.embed_tokens", input: config.hiddenSize,
                                         output: config.vocabularySize, bias: false)
        layers = try (0..<config.layers).map { try TextLayer(config, weights: &weights, index: $0) }
        norm = try TextRMSNorm(&weights, "language_model.model.norm", configuration: config)
    }
}

struct LanguageModel {
    let model: TextModel
    let head: InferenceMatrix

    /// The head's frequencies, float32.
    let inverseFrequencies: MLXArray
    /// Of the frequencies, how many follow the time, the row, and the column, in that order.
    let sections: [Int]

    init(_ configuration: PaddleOCRVLConfiguration, weights: inout InferenceWeights) throws {
        model = try TextModel(configuration, weights: &weights)
        head = try weights.matrix("language_model.lm_head", input: configuration.hiddenSize,
                                  output: configuration.vocabularySize, bias: false)

        let dimensions = configuration.headDimensions
        inverseFrequencies = 1 / pow(
            MLXArray(configuration.ropeTheta), MLXArray.arange(0, dimensions, step: 2).asType(.float32) / Float(dimensions))
        sections = configuration.ropeScaling.mropeSection
    }

    /// `positions`: [3, length] (time, row, column), the same in all three for text. The cos and sin of each
    /// position's angles, [1, 1, length, head dimensions], in `type`.
    func rotary(_ positions: MLXArray, type: DType) -> (MLXArray, MLXArray) {
        let angles = positions.asType(.float32).expandedDimensions(axis: -1) * inverseFrequencies
        var start = 0
        var parts: [MLXArray] = []
        for (axis, count) in sections.enumerated() {
            parts.append(angles[axis, 0..., start..<(start + count)])
            start += count
        }
        let shared = concatenated(parts, axis: -1)
        let both = concatenated([shared, shared], axis: -1).expandedDimensions(axes: [0, 1])
        return (MLX.cos(both).asType(type), MLX.sin(both).asType(type))
    }

    /// The logits of the next token after each of `embeddings` ([1, length, dimensions]).
    func callAsFunction(_ embeddings: MLXArray, positions: MLXArray, caches: [KeyValueCache]) -> MLXArray {
        let (cos, sin) = rotary(positions, type: embeddings.dtype)
        var h = embeddings
        for (layer, cache) in zip(model.layers, caches) {
            h = layer(h, cos: cos, sin: sin, cache: cache)
        }
        return head(model.norm(h))
    }
}
