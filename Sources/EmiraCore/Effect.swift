import Foundation

// The exhaustive output vocabulary — the only things the pure core can ask the shell to do. The core
// speaks ids, never pixels: nothing here carries a `CGImage`. Every effect may feed its result back
// as an `Event`.

/// A single instruction from the core to the shell, grouped by the subsystem that executes it.
public enum Effect: Sendable, Equatable, Codable {

    // Truth plane — Accessibility API (`AXUIElementSetAttributeValue`)
    //
    // Each acks with `Event.axLanded(win)`, or `Event.axFailed(win)` when the app refuses or times
    // out. An app that *accepts* the set and then puts the window somewhere else (a minimum size,
    // character-cell quantizing) is not a failure — that is `Event.windowFrameChanged`.

    /// Teleport a real window to `rect` on the virtual strip (the shell Y-flips at its boundary).
    case setFrame(WindowId, Rect)

    /// Park a window off-viewport at a deterministic sliver `slot`. Geometrically a `setFrame`, but
    /// distinct because the shell captures *before* parking and `axLanded` scoping skips park→park.
    case park(WindowId, Rect)

    // Presentation plane — Core Animation (our own overlay layers)
    //
    // Blitted on the main thread inside a `CATransaction` with actions disabled. No ack: these are
    // per-frame writes driven by `Event.tick(dt)` while a transition session is open.

    /// Place a reconstruction layer this frame. Keyed by `LayerId`, not `WindowId`: a window may back
    /// several layers, and the wallpaper layer backs no window at all. **Untagged, and deliberately**:
    /// ids are minted from one watermark for every display, so the compositor routes each to the
    /// surface it built it on and the hottest path in the reducer carries nothing extra.
    case setLayerFrame(LayerId, Rect)

    /// One layer's opacity this frame — a pinching cover's dissolve. A layer is opaque until told otherwise,
    /// and a cover that is not pinching never tells it.
    case setLayerOpacity(LayerId, Double)

    /// Scale one display's window layers about the display's centre this frame — a pinching cover's
    /// shrink and pop. The desktop behind them holds still. Every cover is raised at `1`.
    case setCoverScale(MonitorId, Double)

    /// The floats to stand in for, bottom→top, each either showing or ready to — and take down every
    /// one not named. The whole set every time: a replacement, which the shell diffs. Unacked and gating
    /// nothing, so a machine that cannot film a still simply never sees one appear.
    case setHoists([HoistBinding])

    /// The peeking columns to stand in for — each parked because another display would have drawn it,
    /// and drawn on its own display out of its own pixels — and take down every one not named. The
    /// whole set every time, which the shell diffs, as `setHoists` is. Unacked and gating nothing.
    case setPeeks([PeekBinding])

    /// The windows to draw the desktop back over on one display, bottom→top — that display's whole set
    /// every time, and again unchanged once the desktop settles under it. Unacked; the shell may decline
    /// a binding it cannot back honestly. `ScrimChange` is how the mask gets there, and the core's to say.
    /// `moving` names what emira has written that the window server may not have caught up with.
    case setScrims(MonitorId, [ScrimBinding], ScrimChange, moving: Set<WindowId>)

    /// The parked windows to draw the desktop back over on one display, or `nil` to take the tarp off it.
    /// Sent and re-sent on `setScrims`' terms, since it is cut against the same reading. Unacked.
    case setTarp(MonitorId, Tarp?)

    /// Whether one display is showing its desktop, or the Space of a window in native full screen in front
    /// of it (`State.desktopsUnderFullScreen`). Sent on a change, ahead of `setScrims`. Unacked: the scrim
    /// plane photographs no desktop that is out of sight.
    case setDesktopShown(MonitorId, Bool)

    /// The pins one display's cover must not draw over, so they stay live underneath it. **Silhouettes,
    /// not bands**: these are the pin boxes, the rounding is the shell's to measure, and everything
    /// outside the two is the cover's to draw. The whole set every time, which the shell diffs, as
    /// `setHoists` is. Unacked and gating nothing.
    case setCoverClearing(MonitorId, [PinnedFrame])

    /// Take one reconstruction layer off the screen, until a `setLayerFrame` puts it back — what a
    /// display says about a stand-in it can no longer place. Emitting nothing instead is not "no layer":
    /// it leaves that one at its capture-time frame, which is not a position (`SurfaceCache`).
    case hideLayer(LayerId)

    // Capture — ScreenCaptureKit

    /// Grab a still of `win`'s surface (SCK captures it even when occluded), acked by
    /// `Event.captureReady`. Gating on that ack is what makes the cover opaque before any real
    /// window teleports behind it.
    ///
    /// **The `MonitorId` is whose cover these pixels are for**, and it is here for one thing the store
    /// cannot otherwise know: which display's desktop *base* a batch opening a cover owes. The still
    /// itself is not per display — `SCContentFilter(desktopIndependentWindow:)` is display-independent,
    /// so a window owed by two covers is filmed once and its untagged `captureReady` settles both.
    ///
    /// `size` is the window's size *now*, which decides whether a still kept from an earlier cover may
    /// stand in for this one (`CoverMode.standsIn`) — a window that merely moved is showing the pixels
    /// it was filmed with. Zero for a window the world has lost, which no kept still matches.
    case capture(MonitorId, WindowId, size: Size)

    /// `monitor`'s cover is gone, and these are the windows its next one likely scopes, each at its resting
    /// size: keep a still of each, so that cover can stand in for it (`CoverMode.standsIn`). The whole set,
    /// empty included, replacing the last — what `CoverMode.immediateFresh` re-films.
    case keepStills(MonitorId, [WindowId: Size])

    // Transition lifecycle — the layered reconstruction (Compositor)

    /// Open a transition session on one display: build the layered reconstruction and raise it. Carries
    /// the ordered `LayerBinding`s that compose that cover, one per scoped window, z-order bottom→top.
    /// The `MonitorId` is also what binds each `LayerId` to a surface, which is what lets the
    /// per-frame `setLayerFrame` stay untagged.
    case beginTransition(MonitorId, [LayerBinding])

    /// Add layers to an already-raised cover, on top, for windows that entered scope after it opened
    /// — an interrupting command retargets the scroll, and the new destination sweeps windows the
    /// original scope never named. Immediately followed by a `setLayerFrame` for every binding, so a
    /// newcomer is created and placed within one frame.
    case extendCover(MonitorId, [LayerBinding])

    /// Swap one layer's stand-in for the window's own still, which has since landed — a cross-fade of
    /// *contents*, at whatever rect the last tick left the layer at. Emitted only where
    /// `CoverMode.standsIn`. Not a frame of motion, so the shell owns the fade, as it does
    /// `endTransition`'s.
    case refreshLayer(LayerId)

    /// Move one layer to the top of the cover's z-order for the rest of the transition. Only
    /// structural edits need it: two columns trading places pass through each other, and which is on
    /// top is a fact about the command, not derivable from the layout. Re-emitted after every
    /// `extendCover`, which would otherwise bury the mover.
    case elevateLayer(LayerId)

    /// Close one display's transition session: cross-fade back to the real desktop and drop that
    /// cover. Acks with `Event.crossfadeDone`.
    case endTransition(MonitorId)

    // Focus & stacking — AX + `NSRunningApplication`

    /// Give a real window keyboard focus (raise + make key via AX / app activation).
    case focus(WindowId)

    /// Put keyboard focus *back* on a window the user never left — the whole of a `[focus] system-events`
    /// refusal, and the same write as `focus` under a different promise: a correction is owed only to a
    /// window that can still hold focus, where a command is owed whatever the app is busy doing.
    case restoreFocus(WindowId)

    /// Take keyboard focus off every window and hold it on nothing, on this display. macOS moves the
    /// keyboard only onto a window, so a verb that leaves focus on nothing would otherwise leave it on a
    /// window the user can no longer see. Acks with `Event.appActivated`, as `focus` does.
    case focusNothing(MonitorId)

    /// `focus`, reporting back once the window server stacks the window above each of `over` — wherever
    /// they stand, since they are mostly still on their way to it — and above anything foreign in `rect`,
    /// a pin's **band**. The one focus anything in emira waits on.
    case confirmFocus(WindowId, over: Set<WindowId>, within: Rect)

    /// Raise a real window in the z-order without necessarily focusing it (stacking within a column).
    case raise(WindowId)

    // Lifetime — AX

    /// Ask a window to close itself, as clicking its close button would. Deliberately unacked: the app
    /// owns its own close path, so it may put up a save sheet, close later, or refuse outright. The only
    /// truth is the destroy observation, which arrives as `Event.windowDestroyed` like any other close —
    /// so the core changes no state here and the strip closes ranks when (and if) the window really goes.
    case closeWindow(WindowId)

    // Pointer plane — Core Graphics, on the cursor itself

    /// Hide the pointer, or bring it back. The cursor composites above every window including our own
    /// cover, so for the length of a transition it is the only element still describing a desktop the
    /// user has stopped looking at. Unacked: what ends a hide is the user moving the mouse
    /// (`Event.pointerWoke`), not a report that the hide happened.
    case setCursorHidden(Bool)

    /// Put the pointer inside `rect` — a *rect* rather than a point so that "it is already in there" is
    /// a question the instruction can ask, rather than needing a second effect or a core that tracks
    /// the cursor's position.
    ///
    /// Whether being already inside is *enough* is the shell's, read off `[mouse] follows-focus` the
    /// way `[animation] window` is read: the rung changes no geometry the core emits, so the effect
    /// stream is identical under all three of them and the preference stays out of the vocabulary.
    ///
    /// Unacked: a warp posts no event, so there is nothing to hear back.
    case warpPointer(into: Rect)

    // System — a child process

    /// Run a command line through `/bin/sh -c`, fire and forget. The one effect that reaches outside
    /// the desktop, and unacked for the reason `closeWindow` is: what a process does belongs to the
    /// process. A window it opens arrives on its own as `Event.windowCreated`, by the ordinary path.
    case exec(String)

    // Config — the daemon's own settings

    /// Change the in-memory layer over the config file. Unacked: the daemon answers by reloading, and
    /// that arrives as `Event.configChanged`, by the path a save to the file takes.
    case override(OverrideIntent)
}
