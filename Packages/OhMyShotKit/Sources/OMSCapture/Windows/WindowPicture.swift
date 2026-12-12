import Accelerate
import CoreGraphics
import Foundation

nonisolated struct WindowPicture: Sendable {
    let image: CGImage
    var windowPixels: CGRect? = nil

    func frame(around window: CGRect) -> CGRect? {
        guard let windowPixels else { return nil }
        let xScale = window.width / windowPixels.width, yScale = window.height / windowPixels.height
        let height = CGFloat(image.height) * yScale
        return CGRect(x: window.minX - windowPixels.minX * xScale, y: window.maxY + windowPixels.minY * yScale - height,
                      width: CGFloat(image.width) * xScale, height: height)
    }

    /// Only fully covered window pixels may borrow display color. A display has already blended
    /// fractional coverage over the desktop; reusing that RGB would bake it into translucent windows and edges.
    @concurrent static func render(base: CGImage, matte: CGImage, backdrop: CGImage, shadow: Bool) async -> Self {
        let window = CGRect(x: 0, y: 0, width: matte.width, height: matte.height)
        let canvas = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        guard matte.width == backdrop.width, matte.height == backdrop.height,
              let alpha = AlphaPlane(matte), let peak = alpha.peak, peak > 0,
              let threshold = alpha.threshold(at: peak) else { return Self(image: base) }
        let placed = shadow ? threshold.placement(of: window, in: base, peak: peak) : (window == canvas ? window : nil)
        guard let placed, canvas.contains(placed) else { return Self(image: base) }
        let native = Self(image: base, windowPixels: placed)
        guard peak == 255, !Task.isCancelled, let mask = threshold.grayImage else { return native }
        return native.replacingColors(with: backdrop, at: placed, mask: mask, canvas: canvas)
    }

    /// Keeps `base`'s own pixels while recording where the window body sits inside its shadow,
    /// used when a display-bound backdrop omitted the window (e.g. under Stage Manager).
    @concurrent static func native(base: CGImage, matte: CGImage, shadow: Bool) async -> Self {
        let window = CGRect(x: 0, y: 0, width: matte.width, height: matte.height)
        let canvas = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        guard let alpha = AlphaPlane(matte), let peak = alpha.peak, peak > 0,
              let threshold = alpha.threshold(at: peak) else { return Self(image: base) }
        let placed = shadow ? threshold.placement(of: window, in: base, peak: peak) : (window == canvas ? window : nil)
        guard let placed, canvas.contains(placed) else { return Self(image: base) }
        return Self(image: base, windowPixels: placed)
    }

    /// Fast pre-check (< 1 ms) that a display-bound `[window] + wallpaper` backdrop actually shows
    /// the window's own opaque content from `matte`. Ordinary and sidebar-vibrancy windows match
    /// tightly across most opaque pixels; only a full-bleed tinted glass window or a compositor
    /// passthrough that dropped the window disagrees strongly enough to require wallpaper comparison.
    static func backdropShowsWindowContent(matte: CGImage, backdrop: CGImage) -> Bool {
        guard matte.width == backdrop.width, matte.height == backdrop.height,
              matte.width > 0, matte.height > 0,
              let mattePixels = PixelGrid(matte), let backdropPixels = PixelGrid(backdrop) else {
            return false
        }
        var opaqueCount = 0
        var closeCount = 0
        forSampleGrid(width: matte.width, height: matte.height) { x, y in
            let m = mattePixels.pixel(x: x, y: y)
            guard m.a == 255 else { return }
            let b = backdropPixels.pixel(x: x, y: y)
            let diff = max(abs(Int(m.r) - Int(b.r)), abs(Int(m.g) - Int(b.g)), abs(Int(m.b) - Int(b.b)))
            opaqueCount += 1
            if diff <= 4 { closeCount += 1 }
        }
        guard opaqueCount > 0 else { return true }
        return closeCount * 100 >= opaqueCount * 15
    }

    /// Confirms whether `backdrop` (`[window] + wallpaper`) is indistinguishable from `wallpaper`
    /// alone over the window's opaque interior — proving the display-bound filter omitted the window
    /// and showed straight through to the desktop wallpaper.
    static func backdropMatchesWallpaper(matte: CGImage, backdrop: CGImage, wallpaper: CGImage) -> Bool {
        guard matte.width == backdrop.width, matte.height == backdrop.height,
              backdrop.width == wallpaper.width, backdrop.height == wallpaper.height,
              matte.width > 0, matte.height > 0,
              let mattePixels = PixelGrid(matte),
              let backdropPixels = PixelGrid(backdrop),
              let wallpaperPixels = PixelGrid(wallpaper) else {
            return false
        }
        var opaqueCount = 0
        var closeCount = 0
        var totalDiff = 0
        forSampleGrid(width: matte.width, height: matte.height) { x, y in
            guard mattePixels.pixel(x: x, y: y).a == 255 else { return }
            let b = backdropPixels.pixel(x: x, y: y)
            let w = wallpaperPixels.pixel(x: x, y: y)
            let diff = max(abs(Int(b.r) - Int(w.r)), abs(Int(b.g) - Int(w.g)), abs(Int(b.b) - Int(w.b)))
            opaqueCount += 1
            totalDiff += diff
            if diff <= 12 { closeCount += 1 }
        }
        guard opaqueCount > 0 else { return false }
        return closeCount * 100 >= opaqueCount * 90 && totalDiff <= opaqueCount * 8
    }

    private static func forSampleGrid(width: Int, height: Int, body: (Int, Int) -> Void) {
        let stepX = max(1, width / 32)
        let stepY = max(1, height / 32)
        let startX = stepX / 2
        let startY = stepY / 2
        var y = startY
        while y < height {
            var x = startX
            while x < width {
                body(x, y)
                x += stepX
            }
            y += stepY
        }
    }

    /// Zero-copy 32-bit RGB pixel reader for fast grid sampling, falling back to an sRGB RGBA8 buffer
    /// only for unusual pixel formats.
    private struct PixelGrid {
        private let backingData: CFData?
        private let fallbackContext: CGContext?
        private let baseAddress: UnsafePointer<UInt8>
        private let bytesPerRow: Int
        private let rOffset: Int
        private let gOffset: Int
        private let bOffset: Int
        private let aOffset: Int?

        init?(_ image: CGImage) {
            let width = image.width
            let height = image.height
            guard width > 0, height > 0 else { return nil }
            if image.bitsPerComponent == 8, image.bitsPerPixel == 32,
               image.colorSpace?.model == .rgb,
               let offsets = Self.channelOffsets(alphaInfo: image.alphaInfo, bitmapInfo: image.bitmapInfo),
               let data = image.dataProvider?.data,
               let pointer = CFDataGetBytePtr(data),
               image.bytesPerRow >= width * 4,
               CFDataGetLength(data) >= (height - 1) * image.bytesPerRow + width * 4 {
                backingData = data
                fallbackContext = nil
                baseAddress = pointer
                bytesPerRow = image.bytesPerRow
                rOffset = offsets.r
                gOffset = offsets.g
                bOffset = offsets.b
                aOffset = offsets.a
                return
            }
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ), let raw = context.data else { return nil }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            backingData = nil
            fallbackContext = context
            baseAddress = UnsafePointer(raw.assumingMemoryBound(to: UInt8.self))
            bytesPerRow = context.bytesPerRow
            rOffset = 0
            gOffset = 1
            bOffset = 2
            aOffset = 3
        }

        func pixel(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let offset = y * bytesPerRow + x * 4
            let r = baseAddress[offset + rOffset]
            let g = baseAddress[offset + gOffset]
            let b = baseAddress[offset + bOffset]
            let a = aOffset.map { baseAddress[offset + $0] } ?? 255
            return (r, g, b, a)
        }

        private static func channelOffsets(
            alphaInfo: CGImageAlphaInfo, bitmapInfo: CGBitmapInfo
        ) -> (r: Int, g: Int, b: Int, a: Int?)? {
            let order = bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
            guard order == 0 || order == CGBitmapInfo.byteOrder32Little.rawValue
                    || order == CGBitmapInfo.byteOrder32Big.rawValue else { return nil }
            let little = order == CGBitmapInfo.byteOrder32Little.rawValue
            return switch (alphaInfo, little) {
            case (.premultipliedFirst, true), (.first, true): (2, 1, 0, 3)
            case (.noneSkipFirst, true): (2, 1, 0, nil)
            case (.premultipliedFirst, false), (.first, false): (1, 2, 3, 0)
            case (.noneSkipFirst, false): (1, 2, 3, nil)
            case (.premultipliedLast, false), (.last, false): (0, 1, 2, 3)
            case (.noneSkipLast, false): (0, 1, 2, nil)
            case (.premultipliedLast, true), (.last, true): (3, 2, 1, 0)
            case (.noneSkipLast, true): (3, 2, 1, nil)
            default: nil
            }
        }
    }

    /// `image` cut to what it shows: the clear canvas around its pixels with any coverage at all is left out, so a
    /// window with its shadow, anchored at the top-left of a larger picture, comes out centered in its shadow as macOS
    /// draws it. Unchanged when it is clear all over or shows to every edge.
    @concurrent static func trimmed(_ image: CGImage) async -> CGImage {
        guard let shown = AlphaPlane(image)?.threshold(at: 1)?.bounds,
              shown.size != CGSize(width: image.width, height: image.height) else { return image }
        return image.cropping(to: shown) ?? image
    }

    /// A window taken without its shadow, anchored at the top-left corner of a larger `image`, cut to the window's own
    /// `size` in pixels there, clear parts and all, as macOS 26's screenshot gives it: cut to what it shows instead, a
    /// window that draws only a little of itself (a notch app's notch at the top of its strip) would lose its place in
    /// it. When anything shows beyond that corner, the window is not where it was looked for, and is `trimmed`.
    @concurrent static func cornered(_ image: CGImage, size: CGSize) async -> CGImage {
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
              let shown = AlphaPlane(image)?.threshold(at: 1) else { return await trimmed(image) }
        let corner = CGRect(
            x: 0, y: 0, width: min(size.width.rounded(.up), CGFloat(image.width)),
            height: min(size.height.rounded(.up), CGFloat(image.height))
        )
        guard let bounds = shown.bounds else { return image.cropping(to: corner) ?? image }
        guard corner.insetBy(dx: -1, dy: -1).contains(bounds) else { return await trimmed(image) }
        return image.cropping(to: corner.union(bounds)) ?? image
    }

    private func replacingColors(with backdrop: CGImage, at placed: CGRect, mask: CGImage, canvas: CGRect) -> Self {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return self }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: canvas)
        let destination = CGRect(x: placed.minX, y: canvas.height - placed.maxY, width: placed.width, height: placed.height)
        context.clip(to: destination, mask: mask)
        context.draw(backdrop, in: destination)
        return Self(image: context.makeImage() ?? image, windowPixels: placed)
    }

    private struct AlphaPlane {
        let context: CGContext

        init?(_ image: CGImage) {
            guard let alpha = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: nil, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)),
                  alpha.data != nil else { return nil }
            alpha.setBlendMode(.copy)
            alpha.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context = alpha
        }

        var buffer: vImage_Buffer {
            vImage_Buffer(data: context.data, height: vImagePixelCount(context.height), width: vImagePixelCount(context.width),
                          rowBytes: context.bytesPerRow)
        }

        var peak: Int? {
            var source = buffer
            var histogram = [vImagePixelCount](repeating: 0, count: 256)
            guard vImageHistogramCalculation_Planar8(&source, &histogram, 0) == kvImageNoError else { return nil }
            return histogram.lastIndex { $0 > 0 }
        }

        func threshold(at value: Int) -> AlphaPlane? {
            let table: [UInt8] = (0..<256).map { $0 >= value ? 255 : 0 }
            var source = buffer, destination = source
            guard vImageTableLookUp_Planar8(&source, &destination, table, 0) == kvImageNoError else { return nil }
            return self
        }

        func placement(of rect: CGRect, in shadow: CGImage, peak: Int) -> CGRect? {
            guard let inner = bounds, let outer = AlphaPlane(shadow)?.threshold(at: peak)?.bounds,
                  inner.size == outer.size else { return nil }
            return rect.offsetBy(dx: outer.minX - inner.minX, dy: outer.minY - inner.minY)
        }

        var bounds: CGRect? {
            guard let bytes = context.data else { return nil }
            var left = context.width, right = -1, top = context.height, bottom = -1
            for y in 0..<context.height {
                let row = bytes.advanced(by: y * context.bytesPerRow)
                guard let first = memchr(row, 255, context.width) else { continue }
                left = min(left, row.distance(to: first))
                var x = context.width - 1
                let samples = row.assumingMemoryBound(to: UInt8.self)
                while x > right && samples[x] == 0 { x -= 1 }
                right = max(right, x)
                top = min(top, y)
                bottom = y
            }
            guard bottom >= top else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }

        var grayImage: CGImage? {
            guard let provider = context.makeImage()?.dataProvider else { return nil }
            return CGImage(width: context.width, height: context.height, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: context.bytesPerRow, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}
