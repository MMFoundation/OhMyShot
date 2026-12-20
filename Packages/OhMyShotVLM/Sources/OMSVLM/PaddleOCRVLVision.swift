import Foundation
import MLX

// PaddleOCR-VL's vision tower (a SigLIP encoder that takes pictures at their own size), as mlx-vlm 0.7.4 has it
// (models/paddleocr_vl/vision.py), for one picture: one segment, so its attention needs no mask. Weight names are
// mlx-vlm's, which its conversion wrote: query, key, and value in one `qkv`, the patch convolution channels last.

/// Each position's angle per frequency, in float32 as mlx-vlm computes it, then the query or key turned by it.
func rotated(_ x: MLXArray, cos: MLXArray, sin: MLXArray) -> MLXArray {
    let half = x.dim(-1) / 2
    let turned = concatenated([-x[.ellipsis, half...], x[.ellipsis, ..<half]], axis: -1)
    return x * cos + turned * sin
}

struct VisionEmbeddings {
    let patchWeight: MLXArray
    let patchBias: MLXArray
    let patchSize: Int
    let positionEmbedding: InferenceMatrix
    let side: Int

    init(_ config: PaddleOCRVLConfiguration.Vision, weights: inout InferenceWeights) throws {
        patchSize = config.patchSize
        side = config.imageSize / patchSize
        let prefix = "visual.embeddings"
        patchWeight = try weights.tensor("\(prefix).patch_embedding.weight",
                                         [config.hiddenSize, patchSize, patchSize, config.channels])
        patchBias = try weights.tensor("\(prefix).patch_embedding.bias", [config.hiddenSize])
        positionEmbedding = try weights.matrix("\(prefix).position_embedding", input: config.hiddenSize,
                                               output: side * side, bias: false)
    }

    /// `patches`: [count, channels, patch, patch] in the patch convolution's type, row by row of the grid.
    func callAsFunction(_ patches: MLXArray, height: Int, width: Int) -> MLXArray {
        let features = conv2d(patches.transposed(0, 2, 3, 1), patchWeight, stride: .init(patchSize))
        let embedded = (features + patchBias).asType(patchWeight.dtype)
        return embedded.reshaped(patches.dim(0), -1) + positions(height: height, width: width)
    }

    /// The learned grid of position embeddings stretched to `height` × `width` patches (mlx-vlm's
    /// `bilinear_interpolate`, corners not aligned), in the order of the patches.
    func positions(height: Int, width: Int) -> MLXArray {
        let table = positionEmbedding.embeddings(MLXArray.arange(side * side))
        let dimensions = table.dim(-1)
        func samples(_ count: Int) -> MLXArray {
            count == 1 ? MLXArray([Float(0)]) : (MLXArray.arange(count).asType(.float32) + 0.5) * Float(side) / Float(count) - 0.5
        }
        let rows = samples(height), columns = samples(width)
        let rowFloor = floor(rows).asType(.int32), columnFloor = floor(columns).asType(.int32)
        let top = clip(rowFloor, min: 0, max: side - 1), bottom = clip(rowFloor + 1, min: 0, max: side - 1)
        let left = clip(columnFloor, min: 0, max: side - 1), right = clip(columnFloor + 1, min: 0, max: side - 1)
        // From the clipped floors, as mlx-vlm has it: a sample before the first row weighs that row past one.
        let rowWeight = (rows - top).reshaped(height, 1, 1)
        let columnWeight = (columns - left).reshaped(1, width, 1)
        func gather(_ row: MLXArray, _ column: MLXArray) -> MLXArray {
            let index = row.reshaped(height, 1) * side + column.reshaped(1, width)
            return take(table, index.reshaped(-1), axis: 0).reshaped(height, width, dimensions)
        }
        let result = (1 - rowWeight) * (1 - columnWeight) * gather(top, left)
            + (1 - rowWeight) * columnWeight * gather(top, right)
            + rowWeight * (1 - columnWeight) * gather(bottom, left)
            + rowWeight * columnWeight * gather(bottom, right)
        return result.asType(table.dtype).reshaped(-1, dimensions)
    }
}

struct VisionAttention {
    let qkv: InferenceMatrix
    let outProjection: InferenceMatrix
    let heads: Int
    let scale: Float

    init(dimensions: Int, heads: Int, weights: inout InferenceWeights, key: String) throws {
        self.heads = heads
        scale = 1 / Float(dimensions / heads).squareRoot()
        qkv = try weights.matrix("\(key).qkv", input: dimensions, output: dimensions * 3)
        outProjection = try weights.matrix("\(key).out_proj", input: dimensions, output: dimensions)
    }

    /// `x`: [length, dimensions]; `cos`, `sin`: [1, length, 1, head dimensions] in float32.
    func callAsFunction(_ x: MLXArray, cos: MLXArray, sin: MLXArray) -> MLXArray {
        let length = x.dim(0)
        let parts = qkv(x.expandedDimensions(axis: 0)).reshaped(1, length, 3, heads, -1).transposed(2, 0, 1, 3, 4)
        let type = parts.dtype
        let queries = rotated(parts[0], cos: cos, sin: sin).asType(type).transposed(0, 2, 1, 3)
        let keys = rotated(parts[1], cos: cos, sin: sin).asType(type).transposed(0, 2, 1, 3)
        let values = parts[2].transposed(0, 2, 1, 3)
        let output = MLXFast.scaledDotProductAttention(queries: queries, keys: keys, values: values, scale: scale, mask: .none)
        return outProjection(output.transposed(0, 2, 1, 3).reshaped(length, -1))
    }
}

// Preserve MLX's expression order and shapeless compilation for both GELU variants.
private let geluApproximate: @Sendable (MLXArray) -> MLXArray = compile(shapeless: true) { x in
    0.5 * x * (1 + tanh(sqrt(2 / Float.pi) * (x + 0.044715 * x ** 3)))
}

private let gelu: @Sendable (MLXArray) -> MLXArray = compile(shapeless: true) { x in
    x * (1 + erf(x / sqrt(2))) / 2
}

struct VisionMLP {
    let fc1: InferenceMatrix
    let fc2: InferenceMatrix

    init(dimensions: Int, hidden: Int, weights: inout InferenceWeights, key: String) throws {
        fc1 = try weights.matrix("\(key).fc1", input: dimensions, output: hidden)
        fc2 = try weights.matrix("\(key).fc2", input: hidden, output: dimensions)
    }

    /// GELU's tanh approximation (mlx-vlm's `approx="precise"`, the model's `gelu_pytorch_tanh`).
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        fc2(geluApproximate(fc1(x)))
    }
}

struct VisionLayer {
    let norm1: VisionLayerNorm
    let norm2: VisionLayerNorm
    let attention: VisionAttention
    let mlp: VisionMLP

    init(_ config: PaddleOCRVLConfiguration.Vision, weights: inout InferenceWeights, index: Int) throws {
        let key = "visual.layers.\(index)"
        norm1 = try VisionLayerNorm(&weights, "\(key).layer_norm1", dimensions: config.hiddenSize)
        norm2 = try VisionLayerNorm(&weights, "\(key).layer_norm2", dimensions: config.hiddenSize)
        attention = try VisionAttention(dimensions: config.hiddenSize, heads: config.heads, weights: &weights,
                                        key: "\(key).self_attn")
        mlp = try VisionMLP(dimensions: config.hiddenSize, hidden: config.intermediateSize, weights: &weights,
                            key: "\(key).mlp")
    }

    func callAsFunction(_ x: MLXArray, cos: MLXArray, sin: MLXArray) -> MLXArray {
        let h = x + attention(norm1(x), cos: cos, sin: sin)
        return h + mlp(norm2(h))
    }
}

/// Four neighboring patches (2 × 2) into one of the language model's embeddings.
struct VisionProjector {
    let norm: VisionLayerNorm
    let linear1: InferenceMatrix
    let linear2: InferenceMatrix
    let mergeSize: Int

    init(dimensions: Int, output: Int, mergeSize: Int, weights: inout InferenceWeights) throws {
        self.mergeSize = mergeSize
        let merged = dimensions * mergeSize * mergeSize
        norm = try VisionLayerNorm(&weights, "visual.projector.pre_norm", dimensions: dimensions)
        linear1 = try weights.matrix("visual.projector.linear_1", input: merged, output: merged)
        linear2 = try weights.matrix("visual.projector.linear_2", input: merged, output: output)
    }

    func callAsFunction(_ x: MLXArray, height: Int, width: Int) -> MLXArray {
        let x = norm(x)
        let dimensions = x.dim(-1)
        let blocks = x.reshaped(1, height / mergeSize, mergeSize, width / mergeSize, mergeSize, dimensions)
            .transposed(0, 1, 3, 2, 4, 5)
            .reshaped((height / mergeSize) * (width / mergeSize), mergeSize * mergeSize * dimensions)
        return linear2(gelu(linear1(blocks)))
    }
}

struct VisionModel {
    let embeddings: VisionEmbeddings
    let layers: [VisionLayer]
    let postNorm: VisionLayerNorm
    let projector: VisionProjector
    let headDimensions: Int

    init(_ config: PaddleOCRVLConfiguration.Vision, output: Int, weights: inout InferenceWeights) throws {
        headDimensions = config.hiddenSize / config.heads
        embeddings = try VisionEmbeddings(config, weights: &weights)
        layers = try (0..<config.layers).map { try VisionLayer(config, weights: &weights, index: $0) }
        postNorm = try VisionLayerNorm(&weights, "visual.post_layernorm", dimensions: config.hiddenSize,
                                       epsilon: config.layerNormEpsilon)
        projector = try VisionProjector(dimensions: config.hiddenSize, output: output,
                                        mergeSize: config.mergeSize, weights: &weights)
    }

    /// The angles of each patch's row and column: half the head's frequencies turn with the row, half with the
    /// column ([count, head dimensions / 2], float32).
    func rotaryAngles(height: Int, width: Int) -> MLXArray {
        let dimensions = headDimensions / 2
        let inverse = 1 / pow(MLXArray(Float(10000)), MLXArray.arange(0, dimensions, step: 2, dtype: .float32) / Float(dimensions))
        let table = outer(MLXArray.arange(max(height, width)).asType(.float32), inverse)
        let index = MLXArray.arange(height * width)
        let rows = take(table, floorDivide(index, width), axis: 0)
        let columns = take(table, remainder(index, width), axis: 0)
        return concatenated([rows, columns], axis: -1)
    }

    /// The picture's embeddings for the language model, [(height / 2) × (width / 2), output].
    func callAsFunction(_ patches: MLXArray, height: Int, width: Int) -> MLXArray {
        var x = embeddings(patches, height: height, width: width)
        let angles = rotaryAngles(height: height, width: width)
        let cos = tiled(MLX.cos(angles).expandedDimensions(axis: 1), repetitions: [1, 1, 2]).expandedDimensions(axis: 0)
        let sin = tiled(MLX.sin(angles).expandedDimensions(axis: 1), repetitions: [1, 1, 2]).expandedDimensions(axis: 0)
        for layer in layers {
            x = layer(x, cos: cos, sin: sin)
        }
        return projector(postNorm(x), height: height, width: width)
    }
}
