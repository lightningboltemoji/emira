import AppKit
import QuartzCore
import EmiraCore
import EmiraGuide

// A panel is a layer in a window that covers the working area and never moves: a guide's width follows
// the strip's every frame, and a window resized at 120 Hz costs a window-server round trip and a new
// backing store each time. Translucent, so it goes up at full alpha, not the 254 a cover needs.

@MainActor
public final class GuidePanel: GuideSurface {

    private let geometry: ScreenGeometry
    private let window: NSWindow
    private let host: CALayer

    public let backingScale: CGFloat

    private var up: Set<GuideStyle> = []
    private var fading: Set<GuideStyle> = []
    public private(set) var isShown = false

    /// Per style, bumped by every show and fade, so a re-show landing mid-fade isn't undone by the
    /// fade's completion.
    private var generation: [GuideStyle: Int] = [:]

    private static let fadeKey = "fade"

    /// `insets` must be the struts the core lays the strip out with.
    public init(screen: NSScreen, geometry: ScreenGeometry, insets: EdgeInsets = .zero) {
        self.geometry = geometry
        self.backingScale = screen.backingScaleFactor

        let frame = geometry.cocoa(geometry.core(screen.frame).inset(by: insets))
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered,
                          defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.animationBehavior = .none
        window.alphaValue = 0
        window.isReleasedWhenClosed = false

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        host = view.layer ?? CALayer()
        host.contentsScale = backingScale

        window.contentView = view
        // Ordered in now and left in forever, or the system's show-animation pops on the first show.
        window.orderFrontRegardless()
    }

    public func adopt(_ renderer: any GuideRenderer) {
        renderer.layer.opacity = 0
        host.addSublayer(renderer.layer)
    }

    public func isShown(_ renderer: any GuideRenderer) -> Bool { up.contains(renderer.style) }

    /// `panel` is in the core's global, top-left points.
    public func place(_ renderer: any GuideRenderer, at panel: Rect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer.frame = geometry.local(panel, in: window.frame)
        CATransaction.commit()
    }

    public func show(_ renderer: any GuideRenderer) {
        guard up.insert(renderer.style).inserted else { return }
        generation[renderer.style, default: 0] &+= 1
        fading.remove(renderer.style)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer.removeAnimation(forKey: Self.fadeKey)
        renderer.layer.opacity = 1
        CATransaction.commit()

        guard !isShown else { return }
        isShown = true
        window.alphaValue = 1
        window.orderFrontRegardless()
    }

    public func hide(_ renderer: any GuideRenderer, over duration: TimeInterval) {
        let style = renderer.style
        guard up.remove(style) != nil else { return }
        generation[style, default: 0] &+= 1
        let mine = generation[style]
        let layer = renderer.layer

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guard duration > 0 else {
            layer.removeAnimation(forKey: Self.fadeKey)
            layer.opacity = 0
            CATransaction.commit()
            return settle()
        }
        fading.insert(style)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation[style] == mine else { return }
                self.fading.remove(style)
                self.settle()
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.opacity
        fade.duration = duration
        layer.opacity = 0
        layer.add(fade, forKey: Self.fadeKey)
        CATransaction.commit()
    }

    public func retire() {
        for style in up.union(fading) { generation[style, default: 0] &+= 1 }
        up.removeAll()
        fading.removeAll()
        isShown = false
        window.orderOut(nil)
    }

    private func settle() {
        guard up.isEmpty, fading.isEmpty, isShown else { return }
        isShown = false
        window.alphaValue = 0
    }
}
