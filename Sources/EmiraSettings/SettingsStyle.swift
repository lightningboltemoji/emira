import AppKit
import QuartzCore
import EmiraCore
import EmiraGuide

public enum SettingsStyle {

    // The scrim

    public static let backdropMaterial: NSVisualEffectView.Material = .hudWindow

    public static let dim: CGFloat = 0.34

    /// One under the shielding level, so a system alert still outranks it.
    public static var scrimLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) - 1)
    }

    // The presentation

    public static let present: TimeInterval = 0.22

    /// Symmetric about its midpoint, so lifting off is setting down played backwards.
    public static var presentCurve: CAMediaTimingFunction {
        CAMediaTimingFunction(name: .easeInEaseOut)
    }

    /// Above one, so it comes from the viewer's side of the glass and settles onto it.
    public static let liftedScale: CGFloat = 1.04

    // The mock monitor

    /// Bounded by the stack: the monitor, the gap and the slab must fit the shortest screen emira runs
    /// on.
    public static let mockWidthFraction: Double = 0.52

    public static let stackGap: CGFloat = 44

    public static let monitorRadius: CGFloat = 14
    public static let monitorShadowOpacity: Float = 0.7
    public static let monitorShadowRadius: CGFloat = 52
    public static let monitorShadowOffset = CGSize(width: 0, height: -18)

    /// Drawn over everything inside the monitor, so a mark on the display's outermost point is slid in
    /// by its width to show.
    public static var monitorEdge: CGColor { NSColor.white.withAlphaComponent(0.22).cgColor }
    public static let monitorEdgeWidth: CGFloat = 1

    // A mock window: a real one's dimensions, in true points and projected like everything else. Its
    // shadow is `WindowShadow`, the compositor's own, so the small desktop is lit like the big one.

    public static let paneRadius: Double = 11
    public static let paneTitleBandHeight: Double = 28
    public static let stoplightDiameter: Double = 12
    public static let stoplightPitch: Double = 20
    public static let stoplightInset: Double = 20

    public static var paneFill: CGColor { NSColor(calibratedWhite: 0.16, alpha: 1).cgColor }
    public static var paneTitleFill: CGColor { NSColor(calibratedWhite: 0.24, alpha: 1).cgColor }
    public static var paneEdge: CGColor { NSColor.white.withAlphaComponent(0.12).cgColor }
    public static var paneFocusEdge: CGColor { NSColor.controlAccentColor.cgColor }
    public static let paneEdgeWidth: CGFloat = 0.5
    public static let paneFocusEdgeWidth: CGFloat = 1.5

    public static let stoplights: [CGColor] = [
        NSColor.systemRed.cgColor, NSColor.systemYellow.cgColor, NSColor.systemGreen.cgColor,
    ]

    // The marks
    //
    // One accent, the focus ring's: the ring, the marks and the cue are the window speaking about the
    // desktop, and nothing else on the mock uses it. The gutter band flips on the wallpaper beneath it
    // instead, since it lies on a picture of any colour.

    public static var markInk: CGColor { NSColor.controlAccentColor.cgColor }

    public static var gutterOverDark: CGColor { NSColor.white.withAlphaComponent(0.55).cgColor }
    public static var gutterOverLight: CGColor { NSColor.black.withAlphaComponent(0.5).cgColor }

    /// Where "clearly light" starts, for anything that flips on what is underneath it.
    public static let inkFlip: Double = 0.5

    /// In mock points. Deeper than the band, which can be a hairline: what's sampled is the ground it
    /// sits on.
    public static let inkSampleDepth: CGFloat = 24

    /// For furniture. Nothing under 120 ms, which reads as a cut.
    public static let fadeIn: CFTimeInterval = 0.14
    public static let fadeOut: CFTimeInterval = 0.12

    /// The cross-fade when a window's still is retaken at a new size.
    public static let reRender: CFTimeInterval = 0.08

    // The cue

    /// Nearly opaque, or a focus ring behind it shows through the keycap.
    public static var cueFill: CGColor { NSColor.black.withAlphaComponent(0.84).cgColor }
    public static var cueInk: NSColor { .controlAccentColor }
    public static var cueEdge: CGColor { NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor }
    public static var cueDeclinedInk: NSColor { NSColor.white.withAlphaComponent(0.55) }
    public static var cueDeclinedEdge: CGColor { NSColor.white.withAlphaComponent(0.2).cgColor }
    public static let cueDeclinedOpacity: Float = 0.55

    // A mock window's interior (`MockContent`). Fixed rather than following the appearance, as
    // `paneFill` is: the windows portrayed don't repaint when this window's appearance changes.

    public static var contentRule: CGColor { NSColor.white.withAlphaComponent(0.22).cgColor }
    public static var contentFaint: CGColor { NSColor.white.withAlphaComponent(0.09).cgColor }
    public static var contentTitle: CGColor { NSColor.white.withAlphaComponent(0.38).cgColor }
    public static var contentSidebar: CGColor { NSColor.white.withAlphaComponent(0.05).cgColor }
    public static var contentSeam: CGColor { NSColor.black.withAlphaComponent(0.35).cgColor }
    public static var contentPage: CGColor { NSColor(calibratedWhite: 0.21, alpha: 1).cgColor }
    public static var contentBlock: CGColor { NSColor.white.withAlphaComponent(0.14).cgColor }
    public static var contentPill: CGColor { NSColor.white.withAlphaComponent(0.10).cgColor }
    public static var contentTerminal: CGColor { NSColor(calibratedWhite: 0.07, alpha: 1).cgColor }
    public static var contentTerminalInk: CGColor { NSColor.white.withAlphaComponent(0.26).cgColor }
    public static var contentPrompt: CGColor { NSColor.systemGreen.withAlphaComponent(0.7).cgColor }

    // The guide on the mock: higher contrast than the daemon's palette, since a tile here is a couple of
    // points across. Shape and placement are the renderer's either way.

    public static var guidePalette: GuidePalette {
        GuidePalette(panelFill: NSColor.black.withAlphaComponent(0.55).cgColor,
                     panelEdge: NSColor.white.withAlphaComponent(0.28).cgColor,
                     tileFill: NSColor.white.withAlphaComponent(0.38).cgColor,
                     separator: NSColor.white.withAlphaComponent(0.30).cgColor,
                     viewportEdge: NSColor.white.withAlphaComponent(0.55).cgColor,
                     ring: paneFocusEdge,
                     label: NSColor.white.withAlphaComponent(0.72).cgColor,
                     labelFocused: NSColor.white.cgColor,
                     focusFill: paneFocusEdge)
    }

    // The control slab

    public static let slabWidth: CGFloat = 760
    public static let slabRadius: CGFloat = 20
    public static var slabEdge: CGColor { NSColor.white.withAlphaComponent(0.16).cgColor }
    public static let slabInset: CGFloat = 24
}
