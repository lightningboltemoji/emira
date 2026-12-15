import AppKit
import QuartzCore
import EmiraCore

struct Wallpaper {
    let image: CGImage?
    let gravity: CALayerContentsGravity
    let fill: NSColor

    /// macOS reports Fill Screen as `.scaleProportionallyUpOrDown` with `allowClipping`, and Fit to
    /// Screen as the same scaling without it.
    @MainActor
    static func current(for screen: NSScreen) -> Wallpaper {
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let fill = (options[.fillColor] as? NSColor) ?? .windowBackgroundColor
        let scaling = (options[.imageScaling] as? UInt).flatMap(NSImageScaling.init(rawValue:))
        let clips = (options[.allowClipping] as? Bool) ?? true

        var image: CGImage?
        if let url = NSWorkspace.shared.desktopImageURL(for: screen),
           let loaded = NSImage(contentsOf: url) {
            // The native pixels, not the `NSImage`: a layer resolves that through its size in points,
            // which a photo reports as its pixel count, so at 2x it asks for pixels that don't exist.
            var rect = CGRect(origin: .zero, size: loaded.size)
            image = loaded.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        return Wallpaper(image: image, gravity: Self.gravity(for: scaling, clipping: clips), fill: fill)
    }

    static func gravity(for scaling: NSImageScaling?,
                        clipping: Bool) -> CALayerContentsGravity {
        switch scaling {
        case .scaleAxesIndependently: return .resize                      // Stretch
        case .scaleNone:              return .center                      // Centre, at native size
        default:                      return clipping ? .resizeAspectFill : .resizeAspect
        }
    }

    /// `region` is in the layer's points, origin top left. Rec. 709 on the stored sRGB values:
    /// linearizing would move the number less than the gap between clearly light and clearly dark, the
    /// only distinction drawn from it.
    func luminance(of region: CGRect, layer size: CGSize) -> Double {
        guard let image, region.width > 0, region.height > 0, size.width > 0, size.height > 0 else {
            return Self.luminance(of: fill)
        }
        guard let source = sourceRect(for: region, layer: size, image: image),
              let cropped = image.cropping(to: source),
              let sampled = Self.average(of: cropped) else {
            return Self.luminance(of: fill)
        }
        return sampled
    }

    func luminanceUnderMenuBar(layer size: CGSize, band: CGFloat) -> Double {
        luminance(of: CGRect(x: 0, y: 0, width: size.width, height: band), layer: size)
    }

    /// In the image's pixels; `nil` where the picture doesn't reach, a letterbox showing the fill colour.
    private func sourceRect(for destination: CGRect, layer size: CGSize,
                            image: CGImage) -> CGRect? {
        let pixels = CGSize(width: image.width, height: image.height)
        guard pixels.width > 0, pixels.height > 0 else { return nil }

        let scale: CGSize
        switch gravity {
        case .resize:
            scale = CGSize(width: size.width / pixels.width, height: size.height / pixels.height)
        case .resizeAspectFill:
            let k = max(size.width / pixels.width, size.height / pixels.height)
            scale = CGSize(width: k, height: k)
        case .center:
            scale = CGSize(width: 1, height: 1)
        default:
            let k = min(size.width / pixels.width, size.height / pixels.height)
            scale = CGSize(width: k, height: k)
        }

        // Every gravity used here centres.
        let drawn = CGRect(x: (size.width - pixels.width * scale.width) / 2,
                           y: (size.height - pixels.height * scale.height) / 2,
                           width: pixels.width * scale.width,
                           height: pixels.height * scale.height)
        let shown = drawn.intersection(destination)
        guard !shown.isNull, shown.width > 0, shown.height > 0 else { return nil }

        return CGRect(x: (shown.minX - drawn.minX) / scale.width,
                      y: (shown.minY - drawn.minY) / scale.height,
                      width: shown.width / scale.width,
                      height: shown.height / scale.height)
    }

    /// Through a small grid rather than one pixel: a 1×1 downscale is at the interpolator's discretion.
    private static func average(of image: CGImage) -> Double? {
        let (w, h) = (16, 4)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: info) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var total = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            total += 0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1])
                + 0.0722 * Double(pixels[i + 2])
        }
        return total / Double(w * h) / 255
    }

    private static func luminance(of color: NSColor) -> Double {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        return 0.2126 * Double(rgb.redComponent) + 0.7152 * Double(rgb.greenComponent)
            + 0.0722 * Double(rgb.blueComponent)
    }
}
