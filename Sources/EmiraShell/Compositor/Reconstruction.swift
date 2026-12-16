import AppKit
import QuartzCore
import EmiraCore
import EmiraGuide
import EmiraMotion

// The core emits the same `setLayerFrame` stream for either `Config.windowAnimation`; only this file
// tells them apart.

/// Two layers in `.stretch`, four in `.crop`: a masking layer can't draw its own shadow, a crop must
/// clip or a shrinking window grows square corners, and a filter draws only inside its own layer's
/// bounds.
private struct CoverLayer {
    let window: WindowId
    let pad: SmearLayer
    /// Carries the image in `.stretch`; in `.crop` only the shadow.
    let root: CALayer
    /// `nil` in `.stretch`, where the capture's own transparent corners round the still.
    let clip: CALayer?
    let still: CALayer?
    let natural: Size
    let veil: CALayer?
    /// `.stretch` keeps the rounding in the still's alpha, not on any layer.
    let cornerRadius: Double
}

@MainActor
public final class Reconstruction: CoverSurface {

    private let overlay: Overlay
    private let monitor: MonitorId
    private let store: any CaptureStore
    private var layers: [LayerId: CoverLayer] = [:]

    /// Bottom to top, including those with no still and so no layer: `drawn` reports them too.
    private var bindings: [LayerBinding] = []
    /// Before the scale, and for bindings with no layer too.
    private var placed: [LayerId: Rect] = [:]
    private var scale = 1.0

    /// Read only when a layer is built, so a reload changes the next cover, not the one up.
    public var animation: WindowAnimation
    /// Read every frame, so a reload lands at once.
    public var motionBlur = MotionBlur()

    /// The desktop's veil, not the core's intent: a stand-in stands for the window as it was filmed,
    /// or the raise pops.
    public var veil: @MainActor (WindowId) -> Double = { _ in 0 }

    /// `nil` also when nothing on the display is veiled, so the cover builds no veil layers.
    public var backdrop: @MainActor (MonitorId) -> CGImage? = { _ in nil }

    /// For the pins the cover is held clear of, which have no still to read it off.
    public var cornerRadius: @MainActor (WindowId) -> Double? = { _ in nil }

    public init(overlay: Overlay, monitor: MonitorId, store: any CaptureStore,
                animation: WindowAnimation = .stretch) {
        self.overlay = overlay
        self.monitor = monitor
        self.store = store
        self.animation = animation
    }

    public func raiseCover(_ bindings: [LayerBinding], onScreen: @escaping @MainActor () -> Void) {
        discardLayers()
        overlay.setScale(1)
        scale = 1
        overlay.setBase(store.base(of: monitor))
        // Inside the frame's transaction, so the base, the layers and their placement reach the window
        // server together.
        addLayers(bindings)
        overlay.raise(onScreen: onScreen)
    }

    public func extendCover(_ bindings: [LayerBinding]) {
        addLayers(bindings)
    }

    public func setClearing(_ pins: [PinnedFrame]) {
        overlay.setClearing(pins.map { pin in
            PinSilhouette(box: overlay.localRect(pin.frame),
                          radius: CGFloat(cornerRadius(pin.window) ?? Self.fallbackCornerRadius))
        })
    }

    public func elevate(_ layer: LayerId) {
        // `addSublayer` on a layer already hosted moves it to the top. The core can name a layer whose
        // window had no still.
        if let index = bindings.firstIndex(where: { $0.layer == layer }) {
            bindings.append(bindings.remove(at: index))
        }
        guard let target = layers[layer] else { return }
        overlay.addLayer(target.pad.layer)
    }

    public func setLayerFrame(_ layer: LayerId, to rect: Rect) {
        if placed[layer] != nil { placed[layer] = rect }
        // Total: a stale id from a closed session, or a window whose capture never arrived.
        guard let target = layers[layer] else { return }
        place(target, at: rect)
    }

    public func setLayerOpacity(_ layer: LayerId, to opacity: Double) {
        guard let target = layers[layer] else { return }
        target.pad.layer.opacity = Float(min(max(opacity, 0), 1))
    }

    public func setScale(_ scale: Double) {
        self.scale = scale
        overlay.setScale(CGFloat(scale))
    }

    public var drawn: [DrawnWindow] {
        // The strip scales about its own centre, and the strip is the display.
        let center = overlay.displayFrame.center
        return bindings.map { binding in
            let rect = (placed[binding.layer] ?? .zero).scaled(by: scale, about: center)
            guard let layer = layers[binding.layer], !layer.pad.layer.isHidden else {
                return DrawnWindow(window: binding.window, frame: rect, opacity: 0,
                                   focused: binding.isFocused, cornerRadius: Self.fallbackCornerRadius)
            }
            return DrawnWindow(window: binding.window, frame: rect, opacity: Double(layer.pad.layer.opacity),
                               focused: binding.isFocused, cornerRadius: layer.cornerRadius)
        }
    }

    public func hideLayer(_ layer: LayerId) {
        // Hidden, not removed: the core may place it again while this cover is up, and a rebuilt layer
        // would need a second still and lose its z-order.
        guard let target = layers[layer] else { return }
        target.pad.layer.isHidden = true
        // Where it reappears isn't a step it took, so nothing smears.
        target.pad.forget()
    }

    public func refreshLayer(_ layer: LayerId) {
        // The still may have been freed with its cover since the ack.
        guard let cover = layers[layer],
              let surface = store.surface(for: cover.window) else { return }
        let target = cover.still ?? cover.root
        guard let previous = target.contents else { return }

        // Explicit: the frame's transaction disables implicit animations.
        let fade = CABasicAnimation(keyPath: "contents")
        fade.fromValue = previous
        fade.duration = Self.refreshDuration
        target.contents = surface.image
        target.add(fade, forKey: "refresh")
    }

    /// Runs outside the frame's transaction, where an implicit action would take a quarter second of
    /// its own.
    public func refreshVeils() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cover in layers.values {
            guard let layer = cover.veil else { continue }
            let wanted = Self.opacity(at: veil(cover.window))
            // The presentation value, so a veil retargeted mid-fade starts from what's on screen.
            let from = layer.presentation()?.opacity ?? layer.opacity
            guard abs(wanted - from) > 0.001 else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.duration = Self.veilDuration
            layer.opacity = wanted
            layer.add(fade, forKey: "veil")
        }
        CATransaction.commit()
    }

    public func dismiss(over duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        overlay.fadeOut(duration: duration) { [weak self] completed in
            if completed { self?.discardLayers() }
            completion()
        }
    }

    private func addLayers(_ bindings: [LayerBinding]) {
        for binding in bindings {
            if placed[binding.layer] == nil {
                self.bindings.append(binding)
                placed[binding.layer] = store.surface(for: binding.window)?.frame ?? .zero
            }
            guard layers[binding.layer] == nil,
                  let surface = store.surface(for: binding.window) else { continue }
            let layer = makeLayer(for: binding, with: surface)
            layers[binding.layer] = layer
            overlay.addLayer(layer.pad.layer)
        }
    }

    private func makeLayer(for binding: LayerBinding, with surface: CapturedSurface) -> CoverLayer {
        let window = binding.window
        let root = CALayer()
        root.contentsScale = overlay.backingScale
        let pad = SmearLayer(hosting: root)
        // A window's system shadow isn't part of its capture.
        WindowShadow.of(focused: binding.isFocused).apply(to: root)
        // Measured off the capture, not a constant: a guessed radius goes stale with the next macOS.
        let radius = CGFloat(surface.corner?.radius ?? Self.fallbackCornerRadius)
        let veiling = backdrop(monitor).map { makeVeil(from: $0, for: window) }

        let cover: CoverLayer
        switch animation {
        case .stretch:
            root.contents = surface.image
            // The still is `frame.size × backingScale` pixels, so `.resize` onto a layer of
            // `frame.size` points is an identity at rest — which is what keeps it sharp.
            root.contentsGravity = .resize
            // No `masksToBounds` and no `shadowPath`: the shadow is derived from the capture's alpha,
            // which is transparent outside the rounded corners, and clipping would cut it away.
            if let veiling {
                // Nothing clips this mode's still but its own alpha, so the veil rounds itself.
                veiling.cornerRadius = radius
                veiling.masksToBounds = true
                root.addSublayer(veiling)
            }
            cover = CoverLayer(window: window, pad: pad, root: root, clip: nil, still: nil,
                               natural: surface.frame.size, veil: veiling, cornerRadius: Double(radius))

        case .crop:
            let clip = CALayer()
            clip.contentsScale = overlay.backingScale
            // During a grow, the only thing covering where the still hasn't reached.
            clip.backgroundColor = Self.scrim
            clip.cornerRadius = radius
            // The crop. It costs `root` its alpha-derived shadow, hence the shadow path.
            clip.masksToBounds = true

            let still = CALayer()
            still.contentsScale = overlay.backingScale
            still.contents = surface.image
            // The still keeps its captured size and overflows the clip. Not `contentsRect`: it measures
            // from the bottom-left on a non-flipped layer, so it would trim a shortening window's title
            // bar.
            still.contentsGravity = .resize
            clip.addSublayer(still)
            if let veiling { clip.addSublayer(veiling) }
            root.addSublayer(clip)

            root.shadowPath = Self.shadowPath(for: .zero, radius: radius)
            cover = CoverLayer(window: window, pad: pad, root: root, clip: clip, still: still,
                               natural: surface.frame.size, veil: veiling, cornerRadius: Double(radius))
        }

        // At its capture's own rect, so neither mode pops at the raise.
        place(cover, at: surface.frame)
        // Not a step the window took (a parked one is filmed at its nub), so nothing to smear.
        pad.forget()
        return cover
    }

    private func makeVeil(from photograph: CGImage, for window: WindowId) -> CALayer {
        let layer = CALayer()
        layer.contents = photograph
        layer.contentsGravity = .resize
        layer.contentsScale = overlay.backingScale
        layer.opacity = Self.opacity(at: veil(window))
        return layer
    }

    private func place(_ cover: CoverLayer, at rect: Rect) {
        let frame = overlay.localRect(rect)
        cover.pad.place(frame, blur: motionBlur)
        cover.pad.layer.isHidden = false
        if let veil = cover.veil {
            veil.frame = CGRect(origin: .zero, size: frame.size)
            // The photograph is the display's, so the crop is the stand-in's share of the display.
            let display = overlay.displayFrame
            veil.contentsRect = CGRect(x: frame.minX / display.width, y: frame.minY / display.height,
                                       width: frame.width / display.width,
                                       height: frame.height / display.height)
        }
        guard let clip = cover.clip, let still = cover.still else { return }   // `.stretch`: that's all
        clip.frame = CGRect(origin: .zero, size: frame.size)
        // Always the still's own size, pinned to the window's top-left, overflowing a shrunk clip.
        still.frame = overlay.localRect(rect.anchoring(cover.natural), within: rect)
        cover.root.shadowPath = Self.shadowPath(for: frame.size, radius: clip.cornerRadius)
    }

    /// Its own transaction, since the dismissal calls it outside the frame's: a sublayer removed with
    /// actions on fades the strip out for a quarter second, and a cover raised inside that shows the
    /// last one's stand-ins frozen over its own.
    private func discardLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers.values { layer.pad.layer.removeFromSuperlayer() }
        CATransaction.commit()
        layers.removeAll()
        bindings.removeAll()
        placed.removeAll()
    }

    /// Over what a growing window has yet to fill: translucent, so the desktop shows through.
    private static var scrim: CGColor {
        NSColor.windowBackgroundColor.withAlphaComponent(0.35).cgColor
    }

    /// A floor rather than a guess: cutting a silhouette short is the error the base can cover.
    private static let fallbackCornerRadius: Double = 12

    /// Well under the dissolve: this happens during the motion, and should be done before the eye
    /// settles.
    private static let refreshDuration: TimeInterval = 0.12

    /// `ScrimWindow.fadeDuration`, the same change off the cover.
    private static let veilDuration: TimeInterval = 0.12

    private static func opacity(at veil: Double) -> Float {
        Float(min(max(veil, 0), 1))
    }

    /// The window's whole extent, not the part the still covers.
    private static func shadowPath(for size: CGSize, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(origin: .zero, size: size),
               cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}
