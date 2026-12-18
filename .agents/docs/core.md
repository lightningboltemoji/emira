# The reducer

`Engine.reduce(State, Event) -> (State, [Effect])` decides everything; the shell performs effects and reports facts. This page is how that loop holds together.

## Four invariants

- **EmiraCore imports Foundation and EmiraMotion, nothing else.** What can't be a value type or an exhaustive enum lives in the shell. That is what makes the reducer testable with no window server.
- **The core owns animation time.** Nothing a window does is a `CAAnimation`: the core keeps current, velocity and target for each animated quantity, advances them on `Event.tick(dt)`, and the shell blits each frame's geometry. Retargeting mid-flight is a new target and the same velocity.
- **Failure is just another event.** An effect may answer (`axLanded`, `axFailed`, `captureReady`, `coverOnScreen`, `coverUnavailable`, `crossfadeDone`, `holdTimeout`), and the reducer is total over `Event`, so a hung app or a vanished window is an ordinary transition.
- **The pump is never re-entrant.** `Runtime.dispatch` during a pump appends to a FIFO and returns, so one event's effects are all issued before the next reduces. macOS makes recursion the default (`orderFront` fires delegates synchronously, an AX call can complete on the calling thread), so a handler that produces an event enqueues it.

## The vocabularies

- `Command`, `Event` and `Effect` are the system's only interfaces: exhaustive, `Codable`, and carrying ids, never an `AXUIElement`, a `CGImage` or a pid.
- **`Command` is the one list of verbs.** The CLI, `[keys]`, the socket and the settings window all reach it through `CommandSyntax`, which is in the core because key bindings in the config need the same spelling. `Vocabulary.usage` is `emira --help`, so every listed verb must do something somewhere; where a layout gives it no meaning it is answered `ok` and changes nothing.
- **`Event` is the replay log**: with `reduce` pure, a sequence of events replays exactly, which is how the reducer suites work. There's no on-disk event log. Nothing enters the pump at the refresh rate but ticks: pointer samples are filtered into one `pointerEntered` crossing outside it, and trackpad travel is summed in the shell and drained just before the tick that paints it. Nothing that only displays state is an `Event`.
- **A new `Effect` needs a plane** in `CompositingExecutor.plane(of:)`, which is exhaustive on purpose: presentation (the cover), capture, hoist, peek, scrim, truth (AX), pointer, system (`exec`) and config (`config override`). A batch is split into contiguous same-plane runs, never reordered: emission order is the reducer's.

## The pump

- `Runtime` is the only caller of `reduce` and the only writer of `State`. After each drain it starts or stops the frame clock on `Motion.needsFrames`, so an idle emira runs no display link, and arms or cancels each cover's deadline.
- `onStateChanged` fires once per drain, not per event: one command cascades through capture, raise, teleport and landings, and an observer of each step would see states the user never does. The menu bar, the guides and `watch` hang off it and diff their own projection.
- Event sources hold an `EventSink`, a weak main-actor closure, so nothing in the shell outlives the pump.

## State

- `State` is `World` (what observation reports), `Workspaces` and `Monitors` (structure), `Motion` (animation), `Config`, and three records nothing observes: `Pointer` (a hide or warp the shell is owed), `Drag` (a button is down, and which window moved under it) and `TrackpadScroll` (a hand is driving one display's viewport).
- What the shell is drawing (hoists, peeks, veils, tarps, cover clearing) is kept on `State` and re-derived by a post-pass that emits only the difference. A record keyed by display is dropped when that display leaves.
- A step that touches two containers is one method on `State` (`setMonitors`, `show`, `exchange`, `move`) rather than a pair a caller must remember; `Workspaces.move` is internal for that reason. `State.layout` is a settable projection of the shown workspace, not a copy.
- **Never two authorities on one number.** Five quantities animate: each display's scroll offset, each column's width, each window's displacement after a structural edit (the layout says where a window belongs; only the lag is animated), the preview guide's focus ring, and the pinch. A layer's frame is its layout frame at the live offset and widths, then displaced; a pinch scales that. The focus ring is outside `isSettled`, so a decoration never holds a cover up.
- A trackpad drag writes the scroll offset outright each frame; at the lift a spring takes over, seeded with the hand's velocity.
- **Ids are never reused.** `WindowId`, `ColumnId` and `LayerId` are minted once, so staleness can't be represented. `ColumnId`s are minted only inside `Layout`, from one allocator shared by every workspace.

## Threads, coordinates, feel

- `@MainActor` pins the runtime, the state and all Core Animation work. The only work off the main thread is AX, on serial per-app lanes, and capture. Nothing in the effect path is `async`, so nothing suspends the pump.
- AX's global space (origin at the primary display's top left) is the core's, and the pointer's. The one Y-flip is in `ScreenGeometry`, at the Cocoa boundary.
- Settle tolerance is in points and lives in the core: a spring's last thousandth of a point takes about as long as its first 900 points, so a unitless epsilon keeps the cover up long after the motion.
- Feel is calculated: for a critically damped spring the distance left is `D(1 + ωt)e^(−ωt)`, so choose the duration and solve for stiffness.

## Where a new thing goes

A decision that needs a system answer and a policy splits: the shell reports the fact as an `Event` and the core decides. `Event.pointerEntered` (fact) against `[focus] follows-pointer` (policy) is the model. A subsystem that touches a framework is a pure model plus an AppKit view (`StatusModel` and `MenuBarItem`), so the interesting half tests without a window server. `X` and `XSyntax` separate a value from its spelling (`Command` and `CommandSyntax`, `Config` and `ConfigSyntax`).
