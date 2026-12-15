import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ScreenCaptureKit
import EmiraCore

// The blur and the shade are baked into each film rather than run by the render server behind a mask
// that moves on every focus change. The photograph is the one input to the veil's blend emira owns,
// and the cover draws the same image, so both planes blend alike.

@MainActor
public final class DesktopCapturer: DesktopFilmer {

    private var scales: [MonitorId: CGFloat]

    public var isFilming: Bool { filming > 0 }
    private var filming = 0

    public init(scales: [MonitorId: CGFloat] = [:]) {
        self.scales = scales
    }

    public func setScales(_ scales: [MonitorId: CGFloat]) {
        self.scales = scales
    }

    public func film(desktopOf monitor: MonitorId, blurredBy radius: Double?, keeping strip: Rect?,
                     then: @escaping @MainActor (DesktopFilm) -> Void) {
        let display = CGDirectDisplayID(monitor.raw)
        let scale = scales[monitor] ?? 2
        filming += 1
        Task {
            // The photograph is taken at native resolution, so the radius crosses into pixels with it.
            let film = await desktop(of: display, scale: scale, sigma: radius.map { $0 * Double(scale) },
                                     strip: strip)
            filming -= 1
            then(film)
        }
    }
}

/// File scope: ScreenCaptureKit's descriptors aren't `Sendable`, and inside a `@MainActor` type this
/// would inherit its isolation.
private func desktop(of display: CGDirectDisplayID, scale: CGFloat,
                     sigma: Double?, strip: Rect?) async -> DesktopFilm {
    let none = DesktopFilm(veiled: nil, strip: nil)
    guard sigma != nil || strip != nil,
          var content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
    else { return none }

    for _ in 0..<desktopAttempts {
        guard let scDisplay = content.displays.first(where: { $0.displayID == display }) else { return none }
        // Every window, ours included. Below layer 0 is the desktop, the wallpaper among it.
        let windows = content.windows.filter { $0.windowLayer >= 0 }
        nonisolated(unsafe) let filter = SCContentFilter(display: scDisplay, excludingWindows: windows)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(Double(scDisplay.width) * scale)
        configuration.height = Int(Double(scDisplay.height) * scale)
        configuration.showsCursor = false
        guard let shot = try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                     configuration: configuration),
              let after = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
        else { return none }
        // A window that came on screen between the read and the shot was not taken out, and a scrim
        // would carry it behind every veil until the next film. Only the read after can say so.
        let excluded = Set(windows.map(\.windowID))
        guard after.windows.contains(where: { $0.windowLayer >= 0 && !excluded.contains($0.windowID) })
        else {
            return DesktopFilm(veiled: sigma.flatMap { frosted(shot, sigma: $0) }.flatMap { shaded($0) },
                               strip: strip.flatMap { copied(shot, cropping: $0, scale: scale) })
        }
        content = after
    }
    return none
}

private let desktopAttempts = 3

/// Copied, not only cropped: a crop would keep the whole display's buffer alive behind a strip a few
/// dozen points wide.
func copied(_ image: CGImage, cropping rect: Rect, scale: CGFloat) -> CGImage? {
    let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                        width: rect.width * scale, height: rect.height * scale).integral
    guard let crop = image.cropping(to: pixels),
          let space = image.colorSpace,
          let context = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    return context.makeImage()
}

/// Shared, since a context compiles its kernels. Linear, since a Gaussian blurs light only in linear
/// light, and extended, since a P3 wallpaper clips in a narrower space.
private let frostContext = CIContext(options: [
    .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) as Any,
])

/// `sigma` is in pixels. Clamped to its own extent first: a blur reads past its edges, and transparency
/// there would leave a band down every side of the display unveiled.
func frosted(_ image: CGImage, sigma: Double) -> CGImage? {
    guard sigma > 0 else { return image }
    let source = CIImage(cgImage: image)
    guard let filter = CIFilter(name: "CIGaussianBlur",
                                parameters: [kCIInputImageKey: source.clampedToExtent(),
                                             kCIInputRadiusKey: sigma]),
          let output = filter.outputImage
    else { return image }
    return frostContext.createCGImage(output, from: source.extent, format: .BGRA8,
                                      colorSpace: image.colorSpace)
}

/// The share of the veil that darkens a window by the desktop's lightness rather than mixing the
/// desktop in.
let veilShade = 0.6

/// Premultiplied `(1 − shade)·D` over alpha `1 − shade·luma(D)`, so a veil `v` over a window `W` lands
/// `W·(1 − v + v·shade·luma(D)) + v·(1 − shade)·D`. In the image's encoded values, because those are
/// what the window server blends.
func shaded(_ image: CGImage, by shade: Double = veilShade) -> CGImage? {
    guard shade > 0 else { return image }
    guard let space = image.colorSpace,
          let format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space,
                                            bitmapInfo: CGBitmapInfo(rawValue:
                                                CGImageAlphaInfo.premultipliedFirst.rawValue
                                                | CGBitmapInfo.byteOrder32Big.rawValue)),
          var buffer = try? vImage_Buffer(cgImage: image, format: format)
    else { return nil }
    defer { buffer.free() }

    // Rows are the input channel and columns the output, both A, R, G, B: vImage multiplies row vectors.
    let divisor: Int32 = 0x1000
    let scale = Double(divisor)
    func term(_ x: Double) -> Int16 { Int16((x * scale).rounded()) }
    let keep = term(1 - shade)
    let matrix: [Int16] = [
        term(1),                  0,    0,    0,
        term(-shade * 0.2126), keep,    0,    0,
        term(-shade * 0.7152),    0, keep,    0,
        term(-shade * 0.0722),    0,    0, keep,
    ]
    let rounding = [Int32](repeating: divisor / 2, count: 4)
    guard vImageMatrixMultiply_ARGB8888(&buffer, &buffer, matrix, divisor, nil, rounding,
                                        vImage_Flags(kvImageNoFlags)) == kvImageNoError
    else { return nil }
    return try? buffer.createCGImage(format: format)
}
