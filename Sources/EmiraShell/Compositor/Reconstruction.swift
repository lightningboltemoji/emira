import AppKit
import QuartzCore
import EmiraCore
import EmiraGuide
import EmiraMotion

// The layer tree inside an `Overlay`: one `CALayer` per window the core scoped into the transition,
// keyed by `LayerId`, over a base layer holding the captured desktop. Layers are built per transition,
// never pooled, and each starts at the rect its capture was taken from, so the raise is
// pixel-identical to what it replaces. This is the only place `Config.windowAnimation` means anything:
// the core emits the same `setLayerFrame` stream either way.

/// One window's stand-in: two layers in `.stretch`, four in `.crop`. The count is forced by Core
/// Animation facts pulling against each other — a masking layer cannot draw its own shadow, a crop must
/// clip or a shrinking window grows square corners, and a filter draws only inside its own layer's bounds.
private struct CoverLayer {
    /// The window this layer stands for — what `refreshLayer` needs to find its still in the store, and
    /// the one thing the `LayerId` key cannot answer.
    let window: WindowId
    /// What the overlay hosts and `setLayerFrame` positions: `root` inside the pad the smear draws into.
    let pad: SmearLayer
    /// The window's extent, inset in `pad`. Carries the image in `.stretch`; in `.crop` only the
    /// shadow, with the window's extent as its bounds.
    let root: CALayer
    /// The rounded silhouette, filled with the scrim and clipping the still to it — `nil` in
    /// `.stretch`, where the capture's own transparent corners do this job.
    let clip: CALayer?
    /// The still at its captured scale, or `nil` in `.stretch` (where `root` carries it directly).
    let still: CALayer?
    /// The still's size in points — unrecoverable from the layer tree once the layer is resized.
    let natural: Size
    /// The scrim's photograph over the window at its veil, cropped to where the stand-in stands — `nil`
    /// when there was no photograph to draw it from, and the stand-in is opaque.
    let veil: CALayer?
    /// Its corners' rounding as read off the capture — what `drawn` reports, since `.stretch` keeps it
    /// in the still's alpha rather than on any layer.
    let cornerRadius: Double
}

/// The `CoverSurface` implementation: builds and animates the reconstruction inside an `Overlay`.
/// One per display — the base is a photograph of *this* screen, and the layers are the windows that
/// are on it.
@MainActor
public final class Reconstruction: CoverSurface {

    private let overlay: Overlay
    /// Which display this reconstruction covers — what picks its base out of the store.
    private let monitor: MonitorId
    /// Where the pixels come from — this transition's stills and this display's desktop base.
    private let store: any CaptureStore
    /// The current transition's layers, keyed by the core's `LayerId`.
    private var layers: [LayerId: CoverLayer] = [:]

    /// Every binding of the current transition, bottom to top — those with no still and so no layer
    /// too, since the window still stands somewhere behind the cover. `drawn` reads it; nothing else.
    private var bindings: [LayerBinding] = []
    /// The rect the core last handed each binding, before the scale: a layer's frame holds it only
    /// after the conversion to the overlay's coordinates, and a binding with no layer holds it nowhere.
    private var placed: [LayerId: Rect] = [:]
    /// What `setScale` last asked for; every raise starts at `1`.
    private var scale = 1.0

    /// How a still is painted into the rect the core hands it. Read only when a layer is *built*, so a
    /// reload landing mid-transition changes the next cover, not the one on screen.
    public var animation: WindowAnimation
    /// How a fast stand-in is smeared across its step. Read every frame, so a reload lands at once.
    public var motionBlur = MotionBlur()

    /// How see-through a window is on the desktop this cover replaces (`Scrims.veil(of:)`) — `0` for
    /// every window until somebody turns the setting on.
    ///
    /// The desktop's veil, not the core's intent. Read when a layer is *built*, for
    /// `LayerBinding.isFocused`'s reason — a stand-in stands for the window as it was filmed, which is
    /// what keeps the raise pixel-identical — and asked again by `refreshVeils` when the answer moves.
    public var veil: @MainActor (WindowId) -> Double = { _ in 0 }

    /// The photograph the scrim draws its veil through (`Scrims.backdrop(of:)`). A stand-in draws its
    /// own through the same one rather than as real alpha, so both planes land the same blend and frost.
    ///
    /// **`nil` is also how the setting being off reaches the cover.** The scrim films no display nobody
    /// is veiling (`Scrims.wantsPhotograph`), so asking for the photograph is the whole of asking
    /// whether this feature is live, and a cover raised under an opaque desktop builds no veil layer to
    /// carry at zero and place every frame.
    public var backdrop: @MainActor (MonitorId) -> CGImage? = { _ in nil }

    /// A window's corner rounding as the capture plane best read it, or `nil` for one nothing has read.
    /// Asked for the pins the cover is held clear of, which have no still to read it off: a pin standing
    /// still is in the base, not in the transition.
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
        // The raise must be atomic — base swap, layer creation and initial placement reach the window
        // server together, inside the transaction `CompositingExecutor` has already opened.
        addLayers(bindings)                          // array order is z-order, bottom→top
        overlay.raise(onScreen: onScreen)
    }

    public func extendCover(_ bindings: [LayerBinding]) {
        // Same construction, no raise. The frame that places the new layers is this one.
        addLayers(bindings)
    }

    public func setClearing(_ pins: [PinnedFrame]) {
        overlay.setClearing(pins.map { pin in
            PinSilhouette(box: overlay.localRect(pin.frame),
                          radius: CGFloat(cornerRadius(pin.window) ?? Self.fallbackCornerRadius))
        })
    }

    public func elevate(_ layer: LayerId) {
        // Core Animation treats `addSublayer` on a layer it already hosts as a reorder to the top, not
        // a duplicate. Total: the core can name a layer whose window had no still.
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
        // Total, as `setLayerFrame` is. Hidden rather than removed: the core may place it again on any
        // later frame — a workspace can come back to this display while the cover it left is still up —
        // and rebuilding the layer would take a second still and lose its z-order.
        guard let target = layers[layer] else { return }
        target.pad.layer.isHidden = true
        // Wherever it comes back is not a step it took, so the frame that shows it again smears nothing.
        target.pad.forget()
    }

    public func refreshLayer(_ layer: LayerId) {
        // Total, for the same reasons `setLayerFrame` is, plus one of its own: the still may have been
        // freed with its cover between the ack and this call.
        guard let cover = layers[layer],
              let surface = store.surface(for: cover.window) else { return }
        // `.crop` carries the image a layer down, under the clip that rounds it; `.stretch` on `root`.
        let target = cover.still ?? cover.root
        guard let previous = target.contents else { return }

        // Explicit: the surrounding frame has implicit animations disabled, and this is not a frame of
        // motion — the geometry is wherever the last tick left it and only the pixels inside change.
        let fade = CABasicAnimation(keyPath: "contents")
        fade.fromValue = previous
        fade.duration = Self.refreshDuration
        target.contents = surface.image
        target.add(fade, forKey: "refresh")
        // The corner radius and `natural` stand: a stand-in matches the window's size, so re-deriving
        // either from these pixels could only move a hard edge by a rounding error.
    }

    /// Bring every stand-in to the veil its window is drawn at now, animated in place — the desktop's
    /// answer moves while a cover is up, and this is what carries the change while the layers are still
    /// travelling. The animation is explicit for `refreshLayer`'s reason, plus one of its own: this runs
    /// outside the transaction the blits share, where an implicit action applies its own quarter second.
    public func refreshVeils() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for cover in layers.values {
            guard let layer = cover.veil else { continue }
            let wanted = Self.opacity(at: veil(cover.window))
            // The presentation value, not the model's: a veil retargeted mid-fade starts from what is
            // on the screen rather than from where the last one was going.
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
            // `completed == false` ⇒ a newer transition owns the layer tree; tearing it down here
            // would delete *its* layers.
            if completed { self?.discardLayers() }
            completion()
        }
    }

    /// Mint and install one layer per binding, bottom→top. A binding whose layer already exists is
    /// skipped. A window with no still gets no layer, and the base shows through where it was.
    ///
    /// **Every binding here belongs to this display**, because a cover does: the session that minted
    /// them names its monitor and `Compositor` routes on it, so the windows offered are the ones on the
    /// strips this screen holds. What a window reaching *past* this display costs is stated in
    /// `SurfaceCapturer`: its far half is left in the neighbouring desktop.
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
        // Synthesized, not captured: a window's system drop-shadow isn't part of its surface. Which of
        // the two macOS draws is the binding's to say — the stand-in for the focused window carries the
        // key window's shadow and the rest carry the other, exactly as the desktop underneath does.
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
            // No `masksToBounds` and no `shadowPath`: a capture is transparent outside the window's
            // rounded corners, so CA derives the shadow from the contents' alpha. Clipping to bounds
            // would square it off and cut it away.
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
            // `clip` is the window's extent and has to paint something: during a grow it is the only
            // thing covering the space the still hasn't reached. Translucent on purpose — see `scrim`.
            clip.backgroundColor = Self.scrim
            clip.cornerRadius = radius
            // This is the crop: it cuts the still off where the window has shrunk past it, rounding
            // as it cuts. It costs `root` its alpha-derived shadow, hence the shadow a layer up.
            clip.masksToBounds = true

            let still = CALayer()
            still.contentsScale = overlay.backingScale
            still.contents = surface.image
            // The still keeps its captured size and overflows the clip when the window shrinks below
            // it. No `contentsRect`: it measures from the *bottom*-left on a non-flipped layer, so
            // trimming would throw away the title bar of a shortening window.
            still.contentsGravity = .resize
            clip.addSublayer(still)
            if let veiling { clip.addSublayer(veiling) }
            root.addSublayer(clip)

            // `root` holds only the shadow and has no contents to derive one from, so the crop states
            // its silhouette outright. Re-stated every frame by `place`.
            root.shadowPath = Self.shadowPath(for: .zero, radius: radius)
            cover = CoverLayer(window: window, pad: pad, root: root, clip: clip, still: still,
                               natural: surface.frame.size, veil: veiling, cornerRadius: Double(radius))
        }

        // A layer starts at its capture's own rect, where the crop is the identity, so neither mode
        // can pop at the raise.
        place(cover, at: surface.frame)
        // But that rect is where the raise is pixel-identical, not somewhere the window travelled from:
        // a parked window is filmed at its nub in a corner, and the core's first placement teleports
        // it to the strip. Not a step, so nothing to smear.
        pad.forget()
        return cover
    }

    /// The scrim's photograph as a layer over one stand-in, at its window's veil. Placed by `place`.
    private func makeVeil(from photograph: CGImage, for window: WindowId) -> CALayer {
        let layer = CALayer()
        layer.contents = photograph
        layer.contentsGravity = .resize
        layer.contentsScale = overlay.backingScale
        layer.opacity = Self.opacity(at: veil(window))
        return layer
    }

    /// Put one stand-in at `rect` for this frame: the window's extent, and — in `.crop` — the part of
    /// its still that reaches.
    private func place(_ cover: CoverLayer, at rect: Rect) {
        let frame = overlay.localRect(rect)
        cover.pad.place(frame, blur: motionBlur)
        // A placed layer is a shown one: `hideLayer` says "the core has no rect for this right now", so
        // being handed one is the whole of the answer coming back.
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

    private func discardLayers() {
        for layer in layers.values { layer.pad.layer.removeFromSuperlayer() }
        layers.removeAll()
        bindings.removeAll()
        placed.removeAll()
    }

    /// The wash over the space a growing window has yet to fill. Translucent so the desktop behind it
    /// shows through; `windowBackgroundColor` follows the user's light/dark appearance for free.
    private static var scrim: CGColor {
        NSColor.windowBackgroundColor.withAlphaComponent(0.35).cgColor
    }

    /// Used where nothing has read a radius: a surface whose pixels could not say
    /// (`CapturedSurface.measuredCorner`), and a pin nothing has read. A floor rather than a guess —
    /// cutting a silhouette short is the error the base can cover.
    private static let fallbackCornerRadius: Double = 12

    /// How long a stand-in takes to become the window's own pixels (`CoverMode.standsIn`). Well under
    /// the cross-fade that ends a transition, because this one happens *during* the motion and its job
    /// is to be finished before the eye has settled anywhere.
    private static let refreshDuration: TimeInterval = 0.12

    /// How long a stand-in takes to change veil — `refreshDuration`'s length for its reason, and
    /// `ScrimWindow.fadeDuration`'s for the same change off the cover.
    private static let veilDuration: TimeInterval = 0.12

    /// A veil as the opacity of the photograph drawn over the stand-in, clamped — the scrim's mask
    /// value for the same window.
    private static func opacity(at veil: Double) -> Float {
        Float(min(max(veil, 0), 1))
    }

    /// The silhouette the shadow is cast from — the window's whole extent, not the fraction the still
    /// currently covers.
    private static func shadowPath(for size: CGSize, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(origin: .zero, size: size),
               cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}
