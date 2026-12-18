import Foundation

public enum Effect: Sendable, Equatable, Codable {

    // Truth plane — AX. Each answers `axLanded` or `axFailed`; an app that accepts a frame and puts the
    // window somewhere else hasn't failed, and that arrives as `windowFrameChanged`.

    case setFrame(WindowId, Rect)

    /// Not a `setFrame`: the shell captures before parking, and `axLanded` scoping skips park→park.
    case park(WindowId, Rect)

    // Presentation plane — our own layers, and nothing here is answered. A set-valued effect carries
    // the whole set every time, which the shell diffs.

    /// Keyed by layer, since a window may back several and the wallpaper none.
    case setLayerFrame(LayerId, Rect)

    /// A layer is opaque until told otherwise.
    case setLayerOpacity(LayerId, Double)

    /// About the display's centre; the desktop behind holds still. Every cover is raised at `1`.
    case setCoverScale(MonitorId, Double)

    /// Bottom to top.
    case setHoists([HoistBinding])

    case setPeeks([PeekBinding])

    /// Bottom to top, and sent again unchanged once the desktop settles. The shell may decline a
    /// binding it can't back honestly. `moving` is what emira has written that the window server may
    /// not show yet.
    case setScrims(MonitorId, [ScrimBinding], ScrimChange, moving: Set<WindowId>)

    /// Sent on `setScrims`' terms, since it's cut against the same reading.
    case setTarp(MonitorId, Tarp?)

    /// `false` while a window in native full screen has its Space in front. Sent on a change, ahead of
    /// `setScrims`, so the scrim plane films no desktop that's out of sight.
    case setDesktopShown(MonitorId, Bool)

    /// The pins a cover mustn't draw over, and an open drawer, so they stay live under it: their boxes,
    /// not their bands, with the rounding left to the shell.
    case setCoverClearing(MonitorId, [PinnedFrame])

    /// Until a `setLayerFrame` puts it back. Emitting nothing instead would leave the layer at its
    /// capture-time frame, which isn't a position.
    case hideLayer(LayerId)

    // Capture — ScreenCaptureKit

    /// The `MonitorId` says which display's desktop base a batch opening a cover owes. The still isn't
    /// per display, so a window two covers owe is filmed once and one `captureReady` settles both.
    /// `size` is the window's now, which decides whether a kept still may stand in; it's zero for a
    /// window the world has lost.
    case capture(MonitorId, WindowId, size: Size)

    /// The whole set, empty included, replacing the last.
    case keepStills(MonitorId, [WindowId: Size])

    // Transition lifecycle — the layered reconstruction (Compositor)

    /// Bindings bottom to top. The `MonitorId` binds each `LayerId` to a surface, which is what lets
    /// `setLayerFrame` go untagged.
    case beginTransition(MonitorId, [LayerBinding])

    /// On top, for windows a retarget swept into scope. Always followed by a `setLayerFrame` for each
    /// binding, so a newcomer is placed in the frame it's made in.
    case extendCover(MonitorId, [LayerBinding])

    /// Cross-fades a stand-in to the window's own still, which has since landed. The shell owns the
    /// fade.
    case refreshLayer(LayerId)

    /// For the rest of the transition. Which of two columns trading places passes on top is the
    /// command's to say, not the layout's. Sent again after every `extendCover`, which would bury it.
    case elevateLayer(LayerId)

    /// `fade` in seconds, which the core prices by whether anything moved under the cover.
    case endTransition(MonitorId, fade: Double)

    // Focus & stacking — AX + `NSRunningApplication`

    case focus(WindowId)

    /// `focus`'s write under a weaker promise: a refusal's correction is owed only to a window that can
    /// still hold focus.
    case restoreFocus(WindowId)

    /// Answered by `appActivated`, as `focus` is.
    case focusNothing(MonitorId)

    /// `focus`, answered once the window server stacks the window above each of `over`, wherever they
    /// stand, and above anything foreign in `within`, a pin's band.
    case confirmFocus(WindowId, over: Set<WindowId>, within: Rect)

    case raise(WindowId)

    // Lifetime — AX

    /// Unacked: the app may put up a save sheet or refuse, so the only answer is `windowDestroyed`, and
    /// the core changes nothing until it comes.
    case closeWindow(WindowId)

    // Pointer plane — Core Graphics, on the cursor itself

    case setCursorHidden(Bool)

    /// A rect, not a point, so the shell can leave a pointer that's already inside, as
    /// `[pointer] follows-focus` says.
    case warpPointer(into: Rect)

    // System — a child process

    case exec(String)

    // Config — the daemon's own settings

    case override(OverrideIntent)
}
