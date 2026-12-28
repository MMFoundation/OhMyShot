import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Synchronization

public enum LiveCompositorError: Error, Equatable, Sendable {
    case invalidFormat
    case invalidProgress
    /// All surfaces are in use. Skip this frame and try again at the next program tick.
    case busy
    case allocation(CVReturn)
}

/// Synchronous compositor for a serial video queue. No GPU resources are acquired before the first render.
public final class LiveCompositor: Sendable {
    private let renderer = Mutex<Renderer?>(nil)

    public init() {}

    /// Both sides of a dissolve share one snapshot of the source frames.
    public func render(
        _ scene: LiveScene, sources: [UUID: LiveFrame], format: LiveFormat,
        previous: LiveScene? = nil, progress: Double = 1
    ) throws -> LiveFrame {
        guard format.isValid else { throw LiveCompositorError.invalidFormat }
        guard progress.isFinite else { throw LiveCompositorError.invalidProgress }
        return try renderer.withLock { state in
            let renderer = state ?? Renderer()
            state = renderer
            return try autoreleasepool {
                var graph = SceneGraph(sources: sources, canvas: CGRect(x: 0, y: 0, width: format.width, height: format.height))
                let image = graph.image(scene, previous: previous, progress: progress)
                return try renderer.draw(image, bounds: graph.canvas)
            }
        }
    }

    /// Release idle surfaces and cached GPU resources. Frames handed to other outputs remain usable.
    public func reset() {
        renderer.withLock { $0 = nil }
    }
}

private final class Renderer {
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let context: CIContext
    private var pool: LiveCanvasPool?

    init() {
        context = CIContext(options: [.workingColorSpace: colorSpace, .cacheIntermediates: false])
    }

    func draw(_ image: CIImage, bounds: CGRect) throws -> LiveFrame {
        if pool?.size != bounds.size {
            pool = try LiveCanvasPool(width: Int(bounds.width), height: Int(bounds.height))
        }
        guard let pool else { throw LiveCompositorError.invalidFormat }
        let buffer = try pool.take()
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = colorSpace
        destination.isFlipped = true
        let task = try context.startTask(toRender: image, from: bounds, to: destination, at: .zero)
        _ = try task.waitUntilCompleted()
        // The compositor works in sRGB. Keep that transfer and the shared Rec.709 primaries
        // explicit so both encoders can apply the same RGB-to-video conversion.
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2,
                              .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB,
                              .shouldPropagate)
        return LiveFrame(buffer)
    }
}

/// Built afresh for each output frame. No reference to a previous input survives a render.
private struct SceneGraph {
    let sources: [UUID: LiveFrame]
    let canvas: CGRect
    private var images: [UUID: CIImage] = [:]

    init(sources: [UUID: LiveFrame], canvas: CGRect) {
        self.sources = sources
        self.canvas = canvas
    }

    mutating func image(_ scene: LiveScene, previous: LiveScene?, progress: Double) -> CIImage {
        guard let previous, progress < 1, previous.layers != scene.layers else { return draw(scene) }
        let from = draw(previous)
        guard progress > 0 else { return from }
        // Blend complete, opaque scenes once. Fading each layer separately would dim shared sources.
        return from.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: draw(scene),
            kCIInputTimeKey: progress
        ]).cropped(to: canvas)
    }

    private mutating func draw(_ scene: LiveScene) -> CIImage {
        var result = CIImage(color: .black).cropped(to: canvas)
        for layer in scene.layers where layer.visible && layer.opacity > 0 && layer.opacity.isFinite {
            guard let target = pixelRect(layer.frame, in: canvas) else { continue }
            let overlay: CIImage
            if let source = source(layer.sourceID),
               let crop = pixelRect(layer.crop, in: source.extent) {
                overlay = fitted(source, crop: crop, target: target, opacity: layer.opacity)
            } else {
                // Cover the entire missing source, including transparent and letterboxed areas.
                // Never reveal the layer below it or substitute another window with a similar title.
                overlay = CIImage(color: CIColor(red: 0.11, green: 0.12, blue: 0.14)).cropped(to: target)
            }
            result = overlay.composited(over: result)
        }
        return result
    }

    private mutating func source(_ id: UUID) -> CIImage? {
        if let image = images[id] { return image }
        guard let frame = sources[id], CVPixelBufferGetPixelFormatType(frame.buffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        let image = CIImage(cvPixelBuffer: frame.buffer)
        images[id] = image
        return image
    }

    /// Convert top-left unit coordinates to Core Image's bottom-left pixel grid. Round inward so a
    /// fractional crop cannot contribute even one partly excluded source pixel.
    private func pixelRect(_ rect: CGRect, in bounds: CGRect) -> CGRect? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.width > 0, rect.size.height > 0 else { return nil }
        // A boundary such as 14 / 100 can round-trip as 14.000000000000002. Correct only
        // floating-point noise before rounding fractional edges in toward the crop.
        func boundary(_ fraction: CGFloat, _ length: CGFloat) -> CGFloat {
            let position = min(1, max(0, fraction)) * length
            let nearest = position.rounded()
            return abs(position - nearest) <= 2 * length.ulp ? nearest : position
        }
        let left = ceil(boundary(rect.minX, bounds.width))
        let top = ceil(boundary(rect.minY, bounds.height))
        let right = floor(boundary(rect.maxX, bounds.width))
        let bottom = floor(boundary(rect.maxY, bounds.height))
        guard right > left, bottom > top else { return nil }
        return CGRect(x: bounds.minX + left, y: bounds.maxY - bottom, width: right - left, height: bottom - top)
    }

    private func fitted(_ image: CIImage, crop: CGRect, target: CGRect, opacity: Double) -> CIImage {
        let scale = min(target.width / crop.width, target.height / crop.height)
        let transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: target.midX - crop.midX * scale, ty: target.midY - crop.midY * scale
        )
        // Replicate only the cropped edge pixels when the resampler requests neighbors outside the crop.
        let fitted = image.cropped(to: crop).clampedToExtent()
            .transformed(by: transform)
            .cropped(to: crop.applying(transform).intersection(target))
        guard opacity < 1 else { return fitted }
        return fitted.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)
        ])
    }
}
