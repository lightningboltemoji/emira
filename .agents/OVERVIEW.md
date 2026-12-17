# Overview

emira is a scrollable-tiling window manager for macOS, after niri. Windows sit in columns on a strip as wide as it needs to be, one strip per workspace, and the screen shows a slice of it. It runs with System Integrity Protection on, so the only way it can move another app's window is the Accessibility API, which is slow and unreliable. To make motion smooth anyway, it films the windows, moves the pictures in windows of its own, and puts the real windows in place behind them. Its nearest kin are AeroSpace (SIP on, public APIs, windows stashed off screen, and the flash on a switch that the cover exists to remove) and yabai (smooth control of other apps' windows with SIP off, which is what we give up).

The name is `emira`, lower case, wherever people read it; `Emira` only where an identifier asks (`EmiraCore`).

## Tenets

When two goals collide, these decide:

1. **SIP stays on.** The toolbox is the public Accessibility API, our own AppKit windows, ScreenCaptureKit and Core Animation. A private symbol is admitted only if it needs no SIP change, decides nothing about where a window goes (without it emira declines rather than guesses), is looked up by name at runtime, and lives in one file. Two pass: the cursor connection (`CursorConnection`) and a window's number (`WindowNumber`).
2. **Placement first, smoothness second.** If placement isn't instant and correct we've failed; if the scroll is also smooth we've won. Animation is never a precondition for placement, and every failure ends in the same geometry.
3. **Two planes.** The truth plane (AX) is where windows are: slow, bound to each app's main thread, free to refuse. The presentation plane is pictures in windows we own: instant. Rearrange on the first, smooth it over on the second. The second shows only real pixels at positions the core derived, never placeholders.
4. **One authority per fact.** A window's workspace is derived from the layout holding it, so a window rule seeds and is never consulted again. The config file is the one source of settings; the settings window and `config override` edit it or lay over it. macOS decides the main display, the stacking order and which app may activate, and emira follows.
5. **What emira takes, it can hand back.** No default keybindings, and gestures and guides are off by default. Quitting places every window in a readable cascade. No state without an exit: the pointer is hidden only while emira can see the motion that unhides it.
6. **Stay small.** emira is not a platform.

Not doing: anything that needs SIP off (SkyLight, code injection, scripting additions); native macOS Spaces, whose animations emira couldn't control; a workspace is a region of the strip's own space, parked off screen.

## Shape

Functional core, imperative shell, and the core owns the clock. `Engine.reduce(State, Event) -> (State, [Effect])` is pure and decides everything; the shell performs the effects and reports results and observations back as events; animation is springs the core advances on each tick. Each module depends only on ones above it:

```
EmiraMotion    springs, curves: scalar motion given dt                 pure
EmiraCore      Command/Event/Effect, State, layout, the reducer         pure, Foundation only
EmiraProtocol  the socket's envelope and framing, the `watch` schemas
EmiraConfig    the config file's text: TOML and the schema              pure
EmiraGuide     how a guide or a stand-in is drawn, at any scale         AppKit, no window
EmiraSettings  the settings window: config and geometry, no reducer     AppKit
EmiraShell     everything that needs a framework, a thread or a system answer
emira-daemon   the app; only wires things together
emira          the CLI: a socket client, and `emira config` on the file
```

## Map

Where each area's code is, and what to read before changing it. This is the only place code and docs are linked.

| Area | Code | Read |
| --- | --- | --- |
| The reducer: vocabularies, state, the pump | `Sources/EmiraCore/`: `Engine.swift`, `Command.swift`, `Event.swift`, `Effect.swift`, `State/`; `Sources/EmiraMotion/`; `Sources/EmiraShell/`: `Runtime.swift`, `Executor.swift` | `.agents/docs/core.md` |
| Layout: strips, cascades, widths, parking, workspaces, displays, rules, pins | `Sources/EmiraCore/`: `Layout/`, `State/World.swift`, `State/Monitors.swift`, `Rules.swift`, `DisplayRules.swift` | `.agents/docs/layout.md` |
| Transitions: the cover, capture, stand-ins | `Sources/EmiraCore/State/`: `Motion.swift`, `Pinch.swift`; `Sources/EmiraShell/`: `Compositor/`, `Capture/`, `Display/`; `Sources/EmiraGuide/`: `SmearLayer.swift`, `WindowShadow.swift` | `.agents/docs/transitions.md` |
| Drawers: a window held off every workspace, summoned over the strip | `Sources/EmiraCore/`: `EngineDrawers.swift`, `State/Drawers.swift`, `DrawerRules.swift` | `.agents/docs/drawers.md` |
| Hoists, peeks, veils and the tarp | `Sources/EmiraCore/State/`: `Hoists.swift`, `Peeks.swift`, `Scrims.swift`, `Tarp.swift`; `Sources/EmiraShell/Compositor/`: `HoistPanels.swift`, `PeekPanels.swift`, `Scrims.swift`, `TarpWindow.swift`, `StackProbe.swift`; `Sources/EmiraShell/Capture/`: `DesktopCapturer.swift`, `CornerSurvey.swift` | `.agents/docs/presentation.md` |
| The truth plane: AX, window identity, reconciliation | `Sources/EmiraShell/`: `AX/`, `WindowRegistry.swift`, `WorldWatcher.swift`, `AppId.swift` | `.agents/docs/ax.md` |
| Focus | `Sources/EmiraCore/Engine.swift`; `Sources/EmiraShell/`: `AX/FocusIntent.swift`, `FocusSink.swift`, `WorldWatcher.swift` | `.agents/docs/focus.md` |
| Keys, trackpad, pointer | `Sources/EmiraCore/KeyChord.swift`; `Sources/EmiraShell/`: `Input/`, `Pointer/` | `.agents/docs/input.md` |
| Config | `Sources/EmiraConfig/`, `Sources/EmiraCore/Config.swift`, `Sources/EmiraShell/Config/`, `config.example.toml` | `.agents/docs/config.md` |
| CLI, socket, `watch` | `Sources/emira/`, `Sources/EmiraProtocol/`, `Sources/EmiraShell/Ipc/`, `Sources/EmiraCore/CommandSyntax.swift` | `.agents/docs/cli.md` |
| Guides | `Sources/EmiraCore/Guide/`, `Sources/EmiraGuide/`, `Sources/EmiraShell/Guide/` | `.agents/docs/guides.md` |
| Settings window | `Sources/EmiraSettings/` | `.agents/docs/settings.md` |
| The app: grants, onboarding, menu bar, quitting | `Sources/emira-daemon/`; `Sources/EmiraShell/`: `Permissions.swift`, `Onboarding/`, `MenuBar/`, `Teardown.swift` | `.agents/docs/app.md` |
| Builds, signing, release | `Makefile`, `Package.swift`, `Resources/`, `.github/workflows/` | `.agents/docs/release.md` |
| The README's video | `.github/demo/` | `.agents/docs/demo.md` |
| The logo and the onboarding wordmark | `.github/logo/`, `Sources/EmiraShell/Onboarding/WordmarkScene.swift` | `.github/logo/README.md` |
