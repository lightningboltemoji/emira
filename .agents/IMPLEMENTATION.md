# emira — Implementation

**Companion to `PRINCIPLES.md`.** `PRINCIPLES.md` is the _why_ — the SIP-on charter, the two-plane model, the
graphics thesis. This document is the _how_: the boundaries, the loops, the state, and the rules a change has to
respect. Where the two disagree, `PRINCIPLES.md` wins on principle and this doc gets corrected.

**What is deliberately not here.** Rejected alternatives, the bug that motivated a line, the numbers that proved
it, the investigation — those live in `changes/<id>.md`, which `git blame` reaches (`.agents/README.md`). This
file carries only what someone needs to _contribute_: where a thing goes, what holds the system together, and
which invariants break the product if you break them. When a paragraph here starts explaining, it has drifted.

Guiding bias, restated: **stay small.** emira is not a platform.

---

## 1. The architectural spine

**Functional core, imperative shell — and the core owns the clock.**

```
                    ┌──────────────────────────────────────────────────┐
   Events  ───────► │            EmiraCore  (pure, no AppKit)          │ ──────► Effects
                    │                                                  │
  · CLI command     │   reduce(State, Event) -> (State, [Effect])      │   · setFrame / park       [AX]
  · hotkey command  │                                                  │   · focus / raise         [AX]
  · AX observation  │   State = World (truth) + Workspaces + Monitors  │   · capture               [SCK]
  · display tick dt │           (structure) + Motion + Config          │   · begin/endTransition   [CA]
  · trackpad swipe  │           + Pointer + Drag + TrackpadScroll      │   · setLayerFrame         [CA]
  · config reload   │                                                  │   · setCursorHidden/warp  [CG]
                    │                                                  │   · exec                  [sh]
                    └──────────────────────────────────────────────────┘   · override        [the daemon]
                             ▲                              │
                             │ feedback events              │ executed by
                             │ (axLanded, captureReady,     ▼
                             │  coverOnScreen, axFailed)   EmiraShell  (AppKit / AX / SCK / CA / CG)
```

Four invariants hold this together. They are the whole design:

1. **`EmiraCore` imports no framework.** Foundation + `EmiraMotion`, nothing else. If a thing can't be a value
   type or an exhaustive `enum`, it lives in the shell. This is what makes the brain unit-testable in isolation.
2. **The core owns animation time.** No `CAAnimation` tweening. The core holds `{current, velocity, target}` per
   animated quantity and advances them on `Event.tick(dt)`; the shell just blits each frame's layer geometry.
   Retargeting mid-flight is pure arithmetic (new target, keep velocity), not a `presentationLayer` teardown.
3. **Effects can fail, and failure is just another event.** Every effect may feed a result back — `axLanded`,
   `axFailed`, `captureReady`, `coverOnScreen`, `coverUnavailable`, `crossfadeDone`, `holdTimeout`. The reducer
   is _total_ over `Event`, so a hung app or a vanished window is a normal transition, not a crash.
4. **The pump is never re-entrant.** `dispatch()` during an active pump **appends to a FIFO and returns**;
   `reduce` never runs inside `reduce`, and event A's effects are fully issued before event B reduces. macOS
   makes accidental recursion the default — `orderFront` fires delegate notifications synchronously, an AX call
   can complete on the calling thread — so any handler producing an event must enqueue, never dispatch inline.
   Interruption and retargeting happen _between_ pumps, still inside one run-loop turn.

Everything else in this document is a consequence of these four.

---

## 2. The three vocabularies

`Command`, `Event` and `Effect` are the system's only interfaces. All three are exhaustive `enum`s in
`EmiraCore`, all three are `Codable`, and none of them carries a framework type — no `AXUIElement`, no
`CGImage`, no pid. Ids only.

**`Command` is the one list of "things you can ask emira to do"**, defined once and reused by every surface, so
a new verb is added in exactly one place: the CLI parses `argv` into it, the hotkey manager maps a chord to it,
the config file binds keys to it, the wire protocol carries it, the core consumes it as `Event.command`.

The rule it lives by: **every verb in it does something.** `Vocabulary.usage` _is_ `emira --help`, and a listed
verb is a promise. That is not automatic — a verb can parse, ride the socket, be answered `ok`, and be inert in
the reducer with the syntax and wire tests green the whole time, because those check that a verb _parses_.

**Its surface spelling is core-side, in `CommandSyntax.swift`, not in the CLI**, because the config file's
keybindings need the identical `argv ↔ Command` mapping and `EmiraConfig` cannot depend on an executable.
`words` is an exhaustive `switch` the compiler checks; a test pins the verb table against it. This is also why
there is **no `swift-argument-parser`**: the grammar is "verb, then at most one word", and the two verbs whose
argument is open text get everything after their own word, unsplit — `exec`, a _shell_ line, and `config`, whose
`override` takes a setting and a value as `config set` does, and whose list values own their spaces. What an
override _names_ the core cannot check, since the schema is `EmiraConfig`'s; the `[keys]` reader and the CLI both
check it before anything is sent, so a typo is a line number or an exit code rather than a press the daemon logs.

**`config` is one namespace across two places, and a verb for the half that is the daemon's.** `check`,
`explain`, `get` and `set` act on the file, so the CLI keeps them and never dials the socket for them;
`config override` acts on the running daemon, so the CLI sends it like any verb, deciding on that one word
(`OverrideIntent.word`). The vocabulary's `config` takes only `override`, which is what keeps a binding from
naming `config set` and reaching a daemon that has no file to write. `--help` lists all five together.

**`debug` is a door beside the vocabulary, not a verb in it.** `Command.debug` carries a `DebugCommand` — the
state dump, and `move`, which puts a window or every window of an app on a workspace the way launch places one a
rule sends elsewhere: no cover, no switch, focus kept unless it was on a window leaving the strip in view. It
exists so a test can stage a desktop in one round trip rather than by walking focus. Being one enum is what
keeps it out of the promise: `Command.parse` refuses it by name, so no `[keys]` binding can reach it and the
settings window never offers it, and only the CLI — which reads `debug` before the vocabulary, as it reads
`config` — can send one. `--help` lists it under its own heading, as unstable.

**A verb is one list for the whole machine, whatever a workspace is doing.** `layout strip|stack` puts the
focused workspace into an arrangement, and eight of the other verbs have no meaning in one of them —
everything about a column's width, a window's height, and which column a window belongs to. Each of those is
a `guard` returning nothing, with a test saying so and a row in §6's table; none of them is removed from
`usage`, which is `emira --help` and cannot be per workspace. That is the rule above bent as far as it goes
and no further: **every verb does something somewhere**, and where it does nothing it does *nothing* rather
than something surprising.

**The table is `Vocabulary`, and the grammar in it is data.** A surface that must _offer_ the vocabulary
rather than read it can call neither `usage` nor `parse`, since both answer only once something has been typed.
So a `Verb` carries its argument as a **shape**, `Verb.Argument`, and the printed grammar is derived from it.
Five shapes carry twenty-five verbs — `Setting.Kind`'s rule one vocabulary over, **one case per shape of
control, never per verb** — and each reads its choices off the type that parses them back. It is top-level
rather than nested in `Command`: a consumer of the _spellings_ is not a consumer of the reducer's input.

**`Event` is the replay log.** Every input to the reducer is a case of it, which is what makes
`(State, Event) → (State, [Effect])` replayable in principle. Two consequences bind the shell: nothing may enter
the pump at the refresh rate that isn't a tick, and nothing that displays state may be an `Event`.

The first has two instances, and the stated cost is the same in both — every dispatch drains
`onStateChanged`, where each guide re-derives its whole layout. Raw pointer samples are filtered into one
`pointerEntered` crossing _outside_ the pump. Trackpad travel is **accumulated in the shell and drained on the
frame boundary**, immediately ahead of the tick that will paint it (`DisplayLinkDriver.onFrame`): the pad
samples at ~120 Hz and the screen may paint at 60, so dispatching per sample would write the viewport twice
between paints and throw the first one away. Riding the frame is what earns the exemption — gesture events
then never exceed the tick rate the pump was already running at, over an interval bounded by a hand.

**`Effect` is the output vocabulary**, grouped by the plane that executes it (§4). Adding one means assigning it
a plane in `CompositingExecutor.plane(of:)`, which is exhaustive on purpose.

---

## 3. Module graph & where things go

Six library targets and two executables. Dependencies point strictly upward; nothing below `EmiraSettings`
imports a framework.

```
EmiraMotion     pure math — springs, easing curves, the scalar Animator.  (zero deps)
    ▲
EmiraCore       pure — geometry, ids, Command/Event/Effect, State, layout engine,
    │           rules, Config values, the Engine reducer.        (deps: EmiraMotion)
    ▲
   ├── EmiraProtocol   Codable request/reply envelope, wire framing, the socket client, and
   │                   `DesktopStatus` and `PresentationStatus`, the schemas `watch` publishes.
   └── EmiraConfig     pure — the TOML grammar and the config schema; text ⇄ `Config`.
    ▲
EmiraGuide      AppKit — the guides' layer tree, and no window; with it the layer pieces a
    │           stand-in needs whichever host draws it (`SmearLayer`, `WindowShadow`). Hosted by
    │           both the settings window and the daemon, which is what makes a preview the same
    │           object. Sees the config and the geometry; may not name the reducer.
    │                          (deps: EmiraCore, EmiraMotion; imports AppKit/QuartzCore)
    ▲
EmiraSettings   AppKit — the settings window: the scrim, the mock desktop, the controls.
    │           Sees the config and the geometry; may not name the reducer.
    │             (deps: EmiraCore, EmiraConfig, EmiraMotion, EmiraGuide; imports AppKit/QuartzCore)
    ▲
EmiraShell      imperative — Runtime, Executor, AX, Capture, Compositor, Guide, Pointer,
    │           Display, Hotkeys, ConfigLoader, IPC, MenuBar, Onboarding, Teardown.
    │  (deps: EmiraCore, EmiraConfig, EmiraProtocol, EmiraSettings, EmiraGuide; imports AppKit/QuartzCore/SCK/AX/Carbon/CG)
    ▲
   ├── emira-daemon   executable — NSApplication accessory host that wires the Runtime, and holds
   │                  the override layer (`EmiraConfig`'s `ConfigOverrides`) over the file.
   └── emira          executable — CLI; socket client, plus `emira config` over the file.
```

Each boundary buys one enforced property:

- **`EmiraMotion` separate from `EmiraCore`** — a scalar solver that can't reach into reconciler state, and is
  testable by feeding `dt` and asserting convergence. Trivially collapsible into `EmiraCore/Animation/` if the
  seam ever stops paying.
- **`EmiraConfig` separate from `EmiraCore`** — the config _values_ stay in core because the reducer reads them;
  what moved out is the _format_. The target is what makes "the settings GUI sees the config and nothing else"
  enforced rather than intended, and it does the same for `emira config` in the other direction.
- **`EmiraGuide` separate from both hosts** — the daemon and the settings window draw the guides with the
  _same_ object, so a preview cannot be a second drawing that merely resembles one. Three things make that
  hold rather than intend it: a renderer takes a `GuideInput` and never a `State` (`ImportFenceTests` scans
  this target too), every cosmetic multiplies by `scale`, and what it is handed is a **`GuideDrawing` — the
  model already run**, by whichever host needed the panel first. `GuideStyle` is the unit both hosts count
  in, `allCases` is the drawing order and the only such list, and a `nil` drawing means _show nothing_ in
  both — a guide left carrying its last frame would answer *where am I* with the place you just left.
  What the core cannot answer about type it **takes as an argument**: `GuideFace` measures a word, both
  hosts pass `GuideTypeface`'s one implementation, and the model stays a function of what it is handed.
  Measuring inside a renderer is the shape that does not work — the settings window needs the panel
  before it draws, so the answer would arrive a frame after the camera that framed it.
- **`EmiraSettings` separate from `EmiraShell`** — a target rather than a folder, for `EmiraConfig`'s reason one
  rung further out: it sees the config and the geometry and nothing else, so a preview cannot reach the reducer.
  The graph does not enforce that on its own — `EmiraConfig` pulls in `EmiraCore` — so `ImportFenceTests` scans
  the sources for `Engine`, `State`, `Event`, `Effect` and `Command` and fails on any of them. The fence reads
  code alone, since the module's own header states the rule by naming all five.
- **`EmiraProtocol` separate from the CLI** — an executable can't be imported, so anything with logic in it is
  untested by construction. Partial writes, a peer hanging up mid-reply, and version-mismatched answers are
  exactly the failures that need tests.
- **The CLI at the bottom** — framework-free and fast to launch. No AX, no CA, no AppKit, no `EmiraShell`.

**Where a new thing goes**, in the order to ask:

| If it…                                                      | it belongs in             |
| ----------------------------------------------------------- | ------------------------- |
| decides _what should happen_ — geometry, policy, sequencing | `EmiraCore`               |
| is scalar motion given `dt`                                 | `EmiraMotion`             |
| is a fact about the config file's _text_                    | `EmiraConfig`             |
| is how a *guide*, or a *stand-in*, is drawn at any scale    | `EmiraGuide`              |
| is how a *setting* is shown, previewed or edited            | `EmiraSettings`           |
| needs a framework, a thread, or a system answer             | `EmiraShell`              |
| only wires things together                                  | `emira-daemon/main.swift` |

If a decision needs a system answer _and_ a policy, split it: the shell reports the fact as an `Event`, the core
decides. `Event.pointerEntered` (fact) versus `[focus] follows-mouse` (policy) is the model case.

---

## 4. The event loop

`Runtime` (`EmiraShell/Runtime.swift`, ~170 lines) is the only place `Engine.reduce` is called and the only
writer of core `State` in the application. It is `@MainActor` and framework-free.

```
dispatch(event)
  └─ queue.append                      ← from any source, at any time, including mid-pump
  └─ if already pumping: return        ← invariant 4
  └─ pump():  while head < queue.count
                (state, effects) = Engine.reduce(state, queue[head])
                executor.execute(effects, feedback: sink)     ← empty batches are skipped
  └─ syncTimeSources()                 ← start/stop the frame clock, arm/cancel each cover's deadline
  └─ onStateChanged(state)             ← once per *drain*, for peripherals that display state
```

**Event sources** all hold an `EventSink` — a `Sendable` struct wrapping a `@MainActor` closure with a weak
capture, so nothing in the shell owns or outlives the pump, and the "cross a thread to get here, deliver on the
main actor" AX boundary is expressed once in one type. The sources are:

`WorldWatcher` (AX observers + `NSWorkspace`) · `DisplayLinkDriver` (ticks) · `HotkeyManager` (Carbon, and a tap for fn) ·
`SocketServer` (the CLI) · `ConfigLoader` (hot reload) · `PointerFocus` / `PointerWake` (filtered samples) ·
and the executors themselves, acking their own effects.

**Effect execution splits by plane.** `CompositingExecutor` splits a batch into **maximal contiguous
same-plane runs** — never partitioned, because emission order is the reducer's to decide — and routes each to
its executor. There are nine planes:

| Plane        | Executor                              | Machinery                                            |
| ------------ | ------------------------------------- | ---------------------------------------------------- |
| presentation | `Reconstruction` (via `CoverSurface`) | Core Animation, main thread, instant                 |
| capture      | `CaptureService`                      | ScreenCaptureKit, own queue, deadline-bounded        |
| hoist        | `HoistPanels` (via `HoistPlane`)      | one `NSWindow` per hoisted float, outside every cover |
| peek         | `PeekPanels` (via `PeekPlane`)        | one `NSWindow` per peek, at the back of its level    |
| scrim        | `Scrims` (via `ScrimPlane`)           | one `NSWindow` per display + the tarp, under covers  |
| truth        | `AXExecutor`                          | AX Mach IPC, serial per-app queues, slow, may refuse |
| pointer      | `PointerExecutor`                     | CoreGraphics on the cursor itself                    |
| system       | `ShellLauncher`                       | `/bin/sh -c`, fire and forget                        |
| config       | the daemon (`onOverride`)             | the layer over the config file, then a reload        |

**The hoist, peek and scrim planes are the presentation plane outside a transition**, and each is its own
plane because nothing it does is a cover's: no base, no session, no ack the reducer counts down, and
windows that outlive every transition. `Effect.setHoists` and `Effect.setPeeks` carry the whole desktop's
set and `Effect.setScrims` and `Effect.setTarp` one display's, each every time, and each plane diffs it.

What the router cannot supply is "cover before teleport" — that is a fact about the _display_, not about
emission order, so it is a phase in the core fenced by `Event.coverOnScreen`, and the two never share a batch.

**The frame clock is gated on `Motion.needsFrames`**, not on the cover being up: the session opens a few
milliseconds before the cover is raised, so the display link's spin-up overlaps the captures and the pre-cover
ticks are inert in the reducer. An idle emira runs no display link at all. `FrameClock` and `HoldTimer` are
protocols so the pump stays headless-testable.

**`onStateChanged` fires once per drain, not once per event.** A single command cascades through capture →
raise → on-screen → teleport → landings, and an observer seeing each step would see states the user never does.
Peripherals that _display_ state (`MenuBarItem`, `Guide`, `DesktopPublisher`) hang off it and diff their own
projection; they are deliberately not `Effect`s. `PointerFocus` is the one exception and holds a `() -> State` reader instead,
because it reads on a _sample_, which is not an event and must not become one.

---

## 5. The transition lifecycle

The hardest part of the system, and the part a change is most likely to break.

**Steady state has no overlay.** At rest the real windows sit at their AX positions and the presentation plane
does not exist. A cover is _ephemeral_: up for the duration of a transition, down on cross-fade.

**A cover is one display's, and so is the session that drives it.** `Motion` holds a `Viewport` per
`MonitorId` — that screen's scroll offset, its session, and the redirect count its deadline re-arms on — so a
transition on one screen leaves the other's desktop alone: nothing photographed there, no cover raised, no video
frozen for the length of a scroll. Every gate below is therefore stated per display. Three things stay
whole-desktop, each for its own reason: the frame clock (one `dt`, §7), the `LayerId` watermark (so an id names
one layer on one screen and the per-frame call can stay untagged), and the per-window displacement and
per-column width animators — keyed by ids that outlive a display, so a window changing screens keeps the
animator carrying it. The cost of that last one is that "which of these is this screen's" is a question `Motion`
cannot answer for itself: `State.contents(of:)` supplies it as `MonitorContents`, and `advance` and the settle
gate take it. Scoping `advance` is load-bearing rather than tidy — a structural edit seeds a displacement the
instant its command lands, and advancing it under *another* display's tick would decay that seed away during
this display's capture head.

- **Idle.** Anything that moves no windows on screen — a focus change that doesn't scroll, a display change, a
  config reload — is executed as direct AX sets. Plain `setFrame` / `park` / `focus`, snap, no cover.
- **Transition.** Anything that moves the strip opens a _session_, including motion nobody asked emira for:
  externally-initiated focus (Cmd-Tab, a Dock click, an app activating itself) reveals its window exactly as the
  `focus` command does.

### The phase machine

`TransitionSession.Phase` is `.capturing → .raising → .covered`, and **only the last lets a real window
move** — with one further condition on that last one, `Motion.mayPlace`: a cover leaving a pinned window
clear may move nothing until the window server says that pin is on top of it (§6, *Pinning*).

```
command                                            (m = the display it acts on)
  └─ Effect.capture(m, win, size:) per scoped win     phase(m) = .capturing
       └─ Event.captureReady × n   (all in ⇒)         ← untagged: marked in every session waiting
            └─ Effect.beginTransition(m, bindings)    phase(m) = .raising
               + elevateLayer + setLayerFrame         ← untagged: routed by layer
                 └─ Event.coverOnScreen(m)            phase(m) = .covered
                      └─ teleport the reals behind it  ← the ONLY teleport batch
                           └─ Event.tick(dt) × N  →  Effect.setLayerFrame
                                └─ m's animators settled AND every scoped axLanded
                                     └─ Effect.endTransition(m) → Event.crossfadeDone(m)
                                          └─ Effect.keepStills(m, [win: size]) next cover's scope  (stands in)
```

**Which calls carry a display and which do not is the whole of the vocabulary change.** A cover belongs to one
screen, so `beginTransition` / `extendCover` / `endTransition` name theirs, and so do the four reports that
answer them. `capture` names one too, for the one thing the store cannot otherwise know: which display's desktop
*base* a batch opening a cover owes. Everything else stays untagged, and deliberately: `captureReady` and
`axLanded` are facts about a **window**, marked in every session waiting on them, so one still and one landing
settle both covers that show it; `setLayerFrame`, `hideLayer`, `elevateLayer` and `refreshLayer` are facts about a **layer**,
which already names one layer on one screen, so the hottest path in the reducer carries nothing extra and the
compositor routes on a dictionary read.

**Why the raise is two steps.** `beginTransition` reaches the window server synchronously, but the display
composes on its own schedule, and an app fast enough to answer an AX set inside that interval would move in the
open. Emission order cannot close that — ordering our own calls says nothing about whose pixels the window
server has ready. So the shell fences the raise and reports `coverOnScreen`, which is the only thing advancing
the phase and the only batch a teleport rides in. `.raising` answers the truth plane exactly as `.capturing`
does — `reassertTruthPlane` writes nothing **for that display** — so an unrelated event landing inside the
window cannot write there either.

**The fence asks two things, because one of them is answerable only by the window server.** Whether a frame has
been shown since the raise is the display's to say, and `CADisplayLink.targetTimestamp` says it: a commit made
before a callback is in that frame or an earlier one. Whether *ours* was in it is not — the display refreshes
whether or not the server is showing what this process commits, and a stretch where it is not shows up as a
cover raised and its layers blitted with none of it reaching the glass, then all of it in one frame. So the
second half asks the window server for the alpha it has *published* for the overlay
(`Overlay.confirmPublished`). `CGWindowListCopyWindowInfo` opens by
synchronizing this process's pending Core Animation commit, so the question does not answer until the raise has
been taken, and a wait of any length is absorbed inside one asking. It is asked off the main thread — nothing is painted while
a cover is `.raising`, so the read contends with no frame commit of ours, which is what makes moving it off the
main actor sound here where it is not in `WorldWatcher.reconcile`.

**A raise is an alpha flip and nothing else.** The overlay is ordered in once and left in, and the top of its
level is re-taken only while the cover is down (`Overlay.orderToFront`, called at build and from the
cross-fade's completion). An ordering call inside the raise is held by the window server for the length of any
window-close animation in flight, and every commit queued behind it with it — which is the deferral the fence
exists to survive, arriving on the one path that could have avoided it.

**And the gate is quantified over displays:** a real window may move only when the cover is up on every display
it is visible on before *or* after the move. A workspace lives on one display, so that is the display holding
it — one placement pass writes each screen's windows at its own viewport (resting where it rests, at the
scroll's end where a cover is up) and skips a screen mid-capture or mid-raise entirely. On one display that is
the rule above with the quantifier written down; on two it is what stops one screen's capture head from freezing
the other's truth plane. What it does *not* cover is a window whose pixels reach past its own display: it is
covered on the screen its workspace lives on, and its far half stays in the neighbouring desktop.

A held display still contributes its share of `World.placedOnScreen`, `World.parkedSlots` and `World.peeks` —
what the last completed pass decided — so the record describes the whole desktop while the writes are only what
the gate allows.

### The close gate, and its bound

A session closes when **both** halves are answered: the animators **it** is waiting on have settled, _and_ every
scoped window has reported `axLanded`. Both halves are that display's: a width still growing holds up the cover
over the screen it is growing on and no other, and the deadline that bounds the wait is one per cover, so an app
hanging under one screen's cover costs the other nothing. The landing wait is **scoped and bounded**:

- **Scoped** to every window the viewport _sweeps_ between its start and end offsets — departing windows count,
  because a failed park leaves a window squatting in view. Only park→park motion is invisible and skippable.
- **Bounded** by `[animation] hold-timeout` (1 s), itself just an `Event`: reveal the truth, keep retrying the
  AX set, reconcile when it lands. A frozen cover is worse than a visibly hung app. The one display it is not
  armed for is one a hand is on (`TrackpadScroll`): a leisurely drag outruns a second, and there is no AX set
  outstanding to wait on until the lift — which is the timeout's own definition rather than an exemption from
  it. The lift's aim is the first `retargetGeneration` bump of the gesture, so the deadline arms fresh exactly
  when the placement pass it bounds is issued.

The wait **grows and never shrinks**: only the _initial_ teleport replaces it, since a later re-teleport that
moves nothing would clear the wait for sets still in flight and cross-fade onto reals that have not arrived.

### Scope, sweep and shoulder

- **The sweep is one query of a wider window.** A viewport of width `w` travelling `a → b` covers
  `[min, max + w]`, so `Layout.sweptWindowIds` needs no new geometry.
- **It carries a shoulder** — the column just outside each end — because a retarget's new stills take a capture
  round trip and nothing holds the layers back while they are out. Not free: the window server serializes
  screenshot requests, so every shouldered window adds ~50 ms of capture queue to every scroll on a 5K display.
  That serialization is the reason `SCKCapturer` takes its batch one capture at a time rather than through a
  task group — overlapping requests does not hide it, it inflates each request — and the reason the batch is
  filmed in an order `CaptureService` chooses: the windows the gate waits on first, the stand-ins' refreshes
  behind them.
- **A cover's layer order is the desktop's, not the layout's.** `Engine.scopeUnion` builds a session's
  window list bottom→top, and inside one workspace it takes layout order for a `strip` — nothing there
  overlaps, so any order produces the same pixels — and `State.stackingOrder` for a `stack`, whose tiles do.
  That is a **read** of the order emira already reconstructs from its focus reports, never an assertion of
  one: no fence, no confirmation round trip, no focus debt, which is the whole difference between this and
  pinning. `Layout.allWindowIds` therefore claims to be layout order and nothing more.
- **A scope grows and never shrinks.** A retarget _widens_ the scope, captures what that adds, and grows the
  raised cover (`Effect.extendCover`) when the still lands. Nothing is removed: a window the old destination
  swept is mid-flight on both planes.
- **The extend gate asks per window, not per session.** An all-or-nothing gate starves under a stream of
  extensions. The _raise_ keeps its all-or-nothing gate, because that one is about the base: a cover raised
  without it is not a cover.
- **Sweep is not `visibleWindowIds`.** That query means "what is on screen" and the reducer parks its
  complement; a shouldered answer there would put two parked columns on the strip.
- **A window handed across displays is the one term of the difference no display can compute.** A structural
  edit animates `before − after`, and each display's geometry answers only for the strips it holds — so a
  travelling window is missing from the _after_ side on the screen it left and from the _before_ side on the
  one it reached, and each sees one frame and no travel at all. `Engine.Crossing` reads the pair instead:
  the frame the source snapshot holds, and the frame the display that now owns its workspace lays it out at.
  Natural frames on every display share **one global space**, so this is a single difference, seeded **once**
  — the displacement animators are the desktop's, and a second seed would double the journey — and read by
  both covers, which is what makes it one window crossing rather than two cutting. The arrival is also the
  only thing an otherwise-still destination has to animate, so it is asked separately from `moves` when
  deciding whether that screen covers at all.
- **A cover names what it draws from elsewhere** (`TransitionSession.carried`). Its own strips cannot place a
  window that has left them, so without this the departing layer has no rect while the strip it left closes
  behind it. Set by the edit that hands the window over, read per frame by `emitLayerFrames`, and answered
  from the display that holds it now — the same global number that display's own cover draws it at.
- **A cover scopes only what its display can draw**, plus whatever it is carrying. Anything else would be
  filmed for a cover that can only hide it, and would hold that session's landing wait on sets another
  screen is writing.
- **The per-frame pass is total over its bindings.** Scope is decided when a session opens and ownership is
  not: a workspace handed to another display leaves the cover it left holding stand-ins with no geometry
  behind them. Each gets `Effect.hideLayer` rather than nothing, because nothing is not "no layer" — it is a
  layer standing at its capture-time frame, which under a mode that stands in is an origin from an older desktop. The
  edit that moves ownership emits that frame itself: a tick skips a settled display, and an edit can change
  what a raised cover draws while leaving that screen nothing to animate.

### Degradation — every exit owes a placement

| Event               | Meaning                                | Response                                                |
| ------------------- | -------------------------------------- | ------------------------------------------------------- |
| `holdTimeout`       | an AX set never landed                 | close, `endTransition`, re-place                        |
| `coverUnavailable`  | the capture plane produced no base     | abandon **before anything moved**, snap                 |
| `axFailed`          | the write's result is not believable   | mark the window's frame unverified, resolve its landing |
| `abandonTransition` | a switch handed no before-geometry     | close, with `finishStructuralEdit` placing behind it    |
| `screensChanged`    | the ground the strip stands on moved   | close **every** cover, `endTransition` each, re-place   |

The last one is quantified over the desktop rather than over the displays that left, and it is the only
exit that is: nothing on any screen is travelling to where it now belongs, and the shell rebuilds the
overlay of every display a reconfiguration touched, so a cover left open would be drawing on a surface
nobody can see. A report that changes **nothing** is exempt, and has to be — `screensChanged` also
arrives redundantly, and closing a cover mid-raise there would write the truth plane with nothing on
the glass to hide it.

`axFailed` records that _we don't know where the window is_ — which is a refused write **and** an accepted one
whose read-back did not answer, since a landing that carries no frame is evidence of nothing. A refusal whose
read-back is where the write sent it is a landing: a window whose size is not settable refuses even the size it
already has, and every pass would write it again. Placement writes
its target into `World` optimistically, which is what keeps a repeated idle event from re-emitting forever, so
the guess would otherwise stand as truth and the placement diff would skip the window forever: a column laid
out around a width its window refused, with no `SizeCorrection` on file to say so. The observers do not repair
it either — an app that refuses a resize *without moving* posts nothing for `WorldWatcher` to read. Marking it
unverified makes that predicate answer `false`. Deliberately **not** a retry — nothing is scheduled — so a hung
app costs one extra set per real event instead of a busy loop.

**A set that timed out is not always a set undone.** The message stays in the app's queue, so a write given up on
can land when the app recovers — measured after a 5 s stall, and not after an 11 s one — and it reaches the core as
the app moving itself. Giving up takes about a second per window, and a quarter of one per group for the
enhanced-UI read: every call is bounded by `AXClient.defaultTimeout`, set **once, on the system-wide element**, the
only one that reaches every other. A timeout on an application element stops there, and a window element obtained
through it waits the system's 1.5 s.

**A read that times out is the app saying nothing, never the app saying no.** A bound that short is routinely
shorter than an app's own stall, so `AXAccess` keeps `.cannotComplete` apart from every other answer (`AXUnanswered`)
wherever a read decides something. A scan's description of a window is all-or-nothing, since a role is decided once
and a missing subrole reads as another kind of window: the app that stops answering ends the pass, and
`ScanAnswer.isComplete` says the rest went unread, so its windows are no departures and the scan is asked again. A
call that always outlasts the bound is never answered by asking again, so the last attempt of a scan waits instead
(`AXClient.patientTimeout`, set on each window element and lifted after, since writes go through it). One attempt
and no longer than that: a call that waits holds the lane, with that app's writes behind it. A report is the only
one coming, so a frame or focus read that went unanswered is asked again, up to `WorldWatcher.maxUnansweredAttempts`
in a row and then on every reconciliation. Asking is cheap where waiting is not: one call at a time, on a lane a write
can still get onto. A write going out takes a frame's question over: its read-back answers it, and a read landing
inside a write would put a frame in the middle of it. A close is a command given once, so `AXExecutor` asks for its
button the same way, pressing nothing until the app has answered, and stops at the same budget: `reconcile` repairs
a state, and a close firing long after it was given is not one. The press is never repeated, since one that timed out
is still in the app's queue.

A snap-path event arriving mid-transition (a `windowCreated` during a scroll) **redirects** the session rather
than returning nothing. Every such path goes through the same opens-or-redirects call the command paths use.

### The modes

- **`smooth`** — springs; the cover dissolves over 220 ms.
- **`snap`** — the same session with **no animator created at all**. An absent animator resolves to the value
  `Layout` derives, so the settle half of the gate is answered from the session's first instant, the cover's
  first blit is the finished strip, and the close waits on `axLanded` alone. Ticks still arrive and the reducer
  drops them. Exit is 40 ms — a seam rather than a jump.
- **`off`** — no cover raised at all, and the one setting that waives a grant: asking for the cover is what makes
  Screen Recording required, so `off` drops the requirement with it (§9). `snap` is on the _asking_ side of that
  line with `smooth` — it animates nothing, but a cover it cannot make of pixels is not a cover.

Every exit length is safe for one reason: a cover is dismissed only once its animators have settled _and_ its
reals have landed, so it always comes off a desktop that already matches it. What a dissolve hides is content
that went stale under the cover, never geometry. The numbers live in `CompositingExecutor`, above the test seam.

`CoverMode` decides when a window _has_ pixels. Under `immediate` and `immediate-fresh` a window whose kept
photograph fits is acked at once; its real capture returns as `Event.captureRefreshed` → `Effect.refreshLayer`, a
cross-fade of one layer's _contents_ that settles no gate — and so is owed for as long as the cover is up, the batch
deadline having settled the acks and nothing else. `SurfaceCache` holds **one photograph per window** — the best one
taken of it, whether or not a cover is showing it — and matches on **size alone**, which is freshness only while the
geometry a size was computed against holds, so a display change drops the lot (`CaptureService.forgetKeptStills`)
and the next cover pays the cold-cache round trip.

A head batch films a window at the size it has *before* the transition, so a window the transition resizes —
`cycle-width`, `grow`, a column widening on a departure, every arrival — would have no stand-in for the next
one. So once a cover is down, the core names what that display's next cover most likely scopes — the windows
on its glass and a shoulder column either side, a sweep that has not picked a direction — each at its size, as
one set replacing the last (`Effect.keepStills`, at `crossfadeDone` unless a new cover has opened there), and
the store films the ones whose kept still no longer fits (`CaptureService.keep`). Most fit, so most transitions
film nothing; the capture plane is idle at that moment, and a film for no cover takes no base and owes no ack.

**Size is the whole of freshness to the match, and none of it to the eye.** A window that kept its size while its
content changed — a terminal typed into for ten minutes — still fits a still as old as the last cover that showed
it, and `immediate` raises over that. `immediate-fresh` films the named set again at rest
(`CaptureService.refresh`): every `refreshInterval` it films each window whose photograph is past half the interval,
so a stand-in is a few seconds old rather than a cover old. One at a time, into an idle window server only, giving
way the moment anything else is filming — the server takes one screenshot at a time and a cover's head is the
latency anyone feels — so a keypress landing on a refresh waits behind the one film in flight and no more. Nothing
is filmed while input has sat for `refreshAttention`: nobody is there to see a stand-in. The set being whole, empty
included, is what keeps a refresh off windows gone to another workspace, filmed for a cover that is not coming. A
refresh is an ordinary `film`, so it lands unpinned and reduced: it buys content, not resolution. With no cover
raised (`transition = off`) the shell runs as `exact`, since there is nothing to stand in for.

The best one is the newest, except where the newest has a hole in it. An app that rasterizes what is on
screen leaves a still transparent where the window hung off the display, and a stand-in built from one
carries that band of nothing back across the glass; so a film measured holed (`CapturedSurface.measuredWhole`)
loses to a held whole film at the same size, and to nothing else — and only while that whole film is younger
than `SurfaceCache.wholeShelfLife`. Past it the whole film is content the window has stopped showing, a call's
video minutes old, and the fresh film with a hole in it is the lesser lie. The cover is then built from a photograph
that has been through `reduced` — soft, and whole, which is the better of the two wrong answers. A batch
whose pixels the store declined asks for no `captureRefreshed`: the layer is already painting what the store
holds.

**A still is its window and whatever is attached inside its frame — never what the window is attached to.**
ScreenCaptureKit films a child window's whole family, parent included, and a parent with a child reaching past
its edge as the union of both, squeezed either way into the one frame it was asked for. So a still is taken at
the resolution its window is drawn at (the macOS 26 screenshot API, which answers a surface's true size), and
one that is not its frame at the filter's `pointPixelScale` is taken again without the window's children
(`surfaceShot`). The retake is kept only if it fits, and only then is the window filmed alone from then on
(`SCKCapturer.alone`), so the second capture is paid once and not in every cover. A still that fits neither (a
frame read before a resize) keeps its children; a sheet inside its window's frame always rides in the stand-in.

**A window its app keeps out of capture is drawn, not filmed.** `NSWindow.sharingType = .none` — a password
manager, an SSO or MFA prompt — and ScreenCaptureKit still answers for the window, with an image its size and
entirely clear: a stand-in that is a window gone from every cover, and a hoist that shows nothing and passes
its click through. The window server says which windows these are (`kCGWindowSharingState`, one
`CGWindowListCreateDescriptionFromArray` per batch), and `SCKCapturer` hands each back as a card instead
(`WindowCard`): its frame, rounded at the corner floor, its app's icon and title, "Hidden from screen
capture". Drawn on the main actor, where the app's icon and the appearance are. It carries no corner reading,
since none was taken, so every plane cuts it at the floor it is drawn at.

**Beside the photographs it keeps each window's corner radius, and nothing that drops a photograph drops
that.** The radius is read off every still as it lands (`CapturedSurface.measuredCorner`), at the scale the
still was drawn at: the alpha deficit of a block at each top corner, an area antialiasing conserves, inverted
from a quarter-disc's. A block is no more than half the window, so it holds one corner and never reaches the
next. A still that is not its window's frame measures nothing. Every read of a still's pixels — this, the hole
test, the reduction — draws it as a copy (`CapturedSurface.context`): in its own colour space and the layout it
was filmed in, because alpha belongs to no colour space, and converting a full-screen still to read a few
alpha values costs more of emira's CPU than the film did.

**What else is clear in a block is in its far strips** — the rows and columns past any corner's reach, where an
opaque window is opaque out to the edge. What both corners show there is a border, and comes off both as the
area it is: the window server animates a window open inside a clear pixel, on two edges or on four, and draws it
part clear at a fractional position. A corner showing more than its partner is unpainted window, from an app
that paints only what is on the display, and the other carries the answer, clear pixels only ever adding to a
deficit. A strip clear further in than a border (`borderLimit`) is no corner at all: a column hanging off both
edges, a translucent window, a fading one.

**A still of the window at rest reads its corner for good; any other reads it near enough to use until one
does** (`CornerReading.isAtRest`). At rest is its frame to the pixel and inside no border. A reading at rest
outranks one taken animating whatever their batches, and of two alike the newer batch wins, because nothing
promises the window is filmed again — an arrival whose opening still already fits its column is not — and an
opening still must not undo the reading of a window that has since settled. The reading outlives the pixels
under every `CoverMode`, the budget and a display change. The scrim is what reads it (`SurfaceCache.corner(of:)`):
it rounds a see-through window at rest, when no photograph need be left, and a cover rounds the pins it is held
clear of by it. A window with no reading at rest — one emira never adopted, which nothing films, or a managed
one only ever filmed animating — is measured by `CornerSurvey` if a veil cut outlines it: by window number,
alone, started only while none of emira's captures is out, and filmed again after a pause until it is read at
rest. Whichever of the two read the window at rest is what it is rounded by (`CornerReading.preferred`); until
one has, the reading taken animating, and `Scrims.fallbackCornerRadius` where nothing has read it at all.

Capture resolution is an entitlement rather than a lifetime. A live cover _pins_ every photograph it paints;
the last release reduces one to quarter scale in place rather than dropping it, and the reduction is both the
memory budget (16× at rest) and the disclosure that keeps a photograph filmed minutes ago from passing for the
window as it is now. Three things follow. A photograph outlives the batch that produced it, so a piece arriving
after its ack deadline or after its cover was superseded is still recorded — the right to _paint_ it lasts as
long as its cover is open, and losing that right is never a reason to forget the pixels. The release is
**synchronous**, because the head batch of the next transition releases the outgoing cover a few lines before
it reads the store for its own stand-ins: a demotion landing a turn later would hand a keypress inside the
cross-fade the film before last. The *reduction* is not — scaling a 5K still down costs tens of milliseconds,
due at the end of every cross-fade — so it runs off the main actor (`Reducer.detached`) and lands only on the
film it was made from, and only while that is still released; a read in between gets the full photograph. And
every photograph carries the batch that took it, because those recordings reach the store in _arrival_ order and a
batch that runs long answers after the one that superseded it — a film is replaced only by a later film, while
the entitlement an overtaken piece carries is recorded regardless, over whatever the store already holds.

---

## 6. State — what lives where

```swift
State = World         // truth: displays (frame + struts), apps, windows, focus, frames, writes in flight, corrections
      + Workspaces    // structure: 36 strips, the shared ColumnId allocator
      + Monitors      // structure: which display owns which workspaces, shows which, and is focused
      + Motion        // animation: a viewport per display (offset + session), column widths, displacements
      + Config        // the parsed values the reducer reads
      + Pointer       // intent the shell is owed: a pending warp, a wanted hide
      + Drag          // a button is down, and which window has moved under it
      + TrackpadScroll // three fingers are down, and whose viewport they are driving
```

Three decisions are **kept** beside those containers rather than re-derived, for the reason
`World.placedOnScreen` is kept: `hoists` (the floats the shell is drawing), `peeks` (the peeking columns it
is standing in for) and `coverClearing` (how far each cover is held off its own edges), each
re-derived by a post-pass that emits only the difference. `owedFocus` is a fourth and is not a projection at
all — it is a debt, and it is on `State` because every exit owes it.

**A kept decision keyed by display is dropped in `setMonitors` when that display leaves**, as the shell drops
its own copy. What a post-pass emits is the difference, so a record outliving its surface diffs equal against
the flush one a returning display is rebuilt with, and the decision is never re-sent.

`State.layout` is a **settable computed projection** of `workspaces[monitors.shown]` — single storage, not a
second authority. Only the genuinely cross-strip queries bypass it: reconcile, `targetFrames`, the placement
walks, and the mutators that mint a `ColumnId`.

**Strip membership is reconciled once, at the top of every event but a tick** (`State.reconcileTiling`), so a
handler starts from strips that match `World`'s tiled set. Inside an event it is reconciled again only after a
mutation of that set, before anything reads a layout: a departure once the window has left, an arrival beside
its anchor, a display change that re-homed a pin, and the placement pass, which the refusal paths fall back on.

**Three joins, and each is one method on `State` because the containers must move together.** Where a step
touches two of them, the pair is not something a caller may be trusted to remember:

- **`setMonitors`** folds `Event.screensChanged`. `World` takes the geometry observation reports, `Monitors`
  re-homes the workspaces around whatever arrived or left, the main display's move is followed, and every
  address a display ends up showing is materialized. A `World` that knows about a display `Monitors` does not
  is a desktop with geometry, no acting monitor and therefore no metrics at all.
- **`exchange`** trades what two displays are showing, in one step — what `followMainDisplay` reaches for. Two
  `show`s cannot do it: the first strands the donor, and the fallback repairing it claims a third address the
  second then makes pointless, so a dock would leave a spare workspace materialized behind it.
- **`show`** switches a monitor's address — the acting one unless a verb names another
  (`move-workspace-to-monitor`). Not one strip per call: the claim dispossesses whichever display held that
  address, and _that_ display falls back to one nothing may ever have materialized, so what the switch owes a
  strip to is every address left on a screen. Which addresses are **occupied** rides along, because the
  fallback prefers one holding a window and only `Workspaces` can answer that.
- **`move`** lands a window on another address, which materializes it — and an address with a strip belongs to
  a display (invariant 2). `Workspaces.move` is internal for exactly this reason: a container that cannot know
  about displays must not be the way in.

**Shown ⇒ materialized** is what the first two hold between them, and it is the assumption every cross-strip
query makes — `placementOrder(shown:)` and `targetFrames(shown:)` are handed the on-screen list, and a name in
it with no strip is a hole in the placement walk and a park ordinal handed out against nothing.

`Pointer` is separate from `World` because every field of `World` is refreshed by observation and these cannot
be: no public API reports cursor visibility, and the window server discards a background hide on activation
without saying so. A record nothing can refresh is a wish, and holding it as one is what makes a hide an
assertion that is re-made rather than a latch that refuses.

`Drag` is beside it on the same argument rather than inside it: a window's frame is observed, but _who moved it_
is reported by nothing. It is a latch, which is exactly the thing `Pointer`'s own paragraph exists to say a hide
is not, so folding one into the other would blur the distinction both depend on.

`TrackpadScroll` is the third on that argument, and not `Motion`'s either: a viewport offset is refreshed by
the spring that owns it, but "a hand is on the trackpad" is reported by nothing and derivable from nothing. It
is `.idle` or `.dragging(MonitorId)` — **one at a time and one display**, since there is one trackpad and the
hand is in one place, latched from `State.acting()` because the fingers are not on a screen and the focused
monitor is the only thing that can answer. There is deliberately **no `gliding` case**: the lift hands the
offset back to a spring aimed at a target, and from that instant every question about it has the answer it has
for a keyboard scroll, so a case that changed no answer would be a second authority on "is a transition in
flight". The latch buys exactly three things, each a question `Motion` cannot answer for itself: **a cover a
hand is still on never closes** (`isReadyToClose(…, hand:)` — a driven offset is settled by construction, so a
paused finger would otherwise cross-fade), the **hold deadline is not armed** for that display (there is no AX
set outstanding to wait on, which is the timeout's own definition rather than an exemption), and the tick
**blits its frame anyway** despite `isSettled` calling it done. **The latch dies with its session**, stated
once as a join over `State` (`closeTransition` / `abortTransition`) rather than repeated at four teardown
sites — a latch outliving its cover would drive a viewport with nothing to hide it and no clock to paint it.

### The five animated quantities

Never two authorities on one number.

1. **Scroll** — one viewport offset **per display**, with every layer frame on that screen derived from it.
   Lockstep is structural rather than maintained; a retarget is one number. The per-workspace scroll
   `Workspaces` remembers is the other half: the live animator is the display's, the memory a switch writes
   out and reads back in is the strip's.

   **It is the one quantity with a second author.** A trackpad drag writes it outright — `driveViewport` is an
   `Animator.snap` minus the `retargetGeneration` bump, so a dragged offset is one that has _already arrived_
   every frame, `advance` is a no-op for it and nothing needs a special case. The two never overlap: a command
   arriving mid-gesture drops the latch and takes the viewport back. At the lift `glideViewport` hands it to a
   spring seeded with the hand's velocity — the one place `Animator.velocity` is written from outside — and
   **which spring a viewport is under is derived from the last aim rather than stored**, since
   `retargetViewport` and `snapViewport` both put it back on the scroll spring before aiming.
2. **Resize** — a column's resolved width (`Motion.columnWidths`), for the same reason: every frame derives from
   it, so the growing column and everything it pushes move together. Retargeted in flight, never restarted.
3. **Structural edit** — the odd one, because an edit that inserts or removes a column makes before and after
   two different `Layout`s, with no number to interpolate. So what goes under a spring is each window's
   **displacement** from where the layout now says it belongs, decaying to zero (`Motion.windowAnimators`,
   `RectAnimator`). Destination stays derived; only the _lag_ is per-window.
4. **The preview guide's focus ring** — a displacement from the focused window's own frame. The odd one out
   because **nothing derives from it**, and three consequences are load-bearing: it is **not in
   `Motion.isSettled`** (a decoration must not hold a cover up), it **never bumps `retargetGeneration`** (a
   focus change must not extend a hung transition's hold), and it **survives `closeTransition()`** (the guide
   outlives the cover by design). Hence `needsFrames = isTransitioning || !isFocusRingSettled`, while
   `syncHold` reads the first term alone. Gated on `guide.preview.enabled` and not on "any guide is on": the
   names guide has no travelling ring, so the animator must not exist for its sake.
5. **The pinch** — a workspace switch drawn as `[animation] workspace = "pinch"` asks for (`Pinch`), shaped by
   `[animation.pinch]`: the strip's **scale** about the display's centre, a spring down to a floor `depth`
   points in from each side edge and a livelier one back past `1` (`damping-ratio`), and a **presence** per
   workspace, the one being left fading out as the one arriving fades in. `overlap` moves the fade out alone:
   at `0` the one leaving is gone before the other appears, so two workspaces are never on screen at once; at
   `1` it goes only once the one arriving is in. The fade in never moves: the one arriving enters at the
   bottom of the pinch whatever the overlap, and the knob shapes only how long the one leaving stays. **The workspace arriving is drawn over every
   one leaving** (`elevationEffects`, emitted at the raise, after each extension and after each
   `beginPinch`), and that is what makes an overlap a cross-fade: stacked the other way, the one leaving
   would thin to the wallpaper over the one arriving, and at `1` the wallpaper never shows where both have a
   window. `duration` stretches every phase by one factor against `Pinch.referenceDuration`, the default's
   start to settle; a deeper pinch or a looser pop moves the settle on its own. A pinch copies the settings
   as it begins, so a reload shapes the next one and never the one on screen; `hold-timeout` still bounds the
   cover it runs on, counted from the switch rather than the raise. The rule for when is one line: under `smooth`, **a display whose shown workspace an edit changes pinches**
   (`StructuralSnapshot.shown`), whichever verb or focus report changed it; one whose workspace stays put
   keeps its motion. It lives on the `TransitionSession`, so it ends with the cover and no teardown knows it
   exists; it is in `isSettled`, so the cover holds until the pop is over; and `beginPinch` bumps
   `retargetGeneration`, since it re-aims what the cover is drawing. A switch landing on a pinch in flight
   carries it on — every workspace from the presence it has, the scale at the speed it is going — so a
   quick 1→2→3 or 1→2→1 never jumps. What it does **not** absorb is (3): a window the edit carries from one
   workspace onto the other (`move-to-workspace-and-focus`) keeps its displacement and is drawn whole, the
   one thing moving through the dissolve.

Every emitted layer frame is one expression: `naturalFrames` resolved at (1) and (2) — the live offset and the
live widths — then `.displaced(by:)` (3). A pinching cover adds (5) on top: one scale for the whole strip, an
opacity per layer, and every workspace still present drawn where it stands on screen rather than a screen
away. The preview guide draws the expression without (5) at another scale, which is why off-screen columns,
vertical workspace slides and animated resizes all arrive there at no cost (`emitLayerFrames`, `GuideModel`).

Departures, arrivals, close, minimize, hide, `move-window`, `consume-or-expel`, `cycle-height` and boot
adoptions all ride the one structural-edit path. A departure simply lacks a _mover_; an arrival is seeded with
**the frame its app opened it at**, which is also the frame the cover captures — that equality is why the raise
does not pop, and it makes a newcomer _travel_ rather than appear.

**An edit carries one before-geometry per display it changes, and each drives its own cover.** A verb that
hands a window or a workspace across the desktop changes what two screens show, and two screens are two
presentation planes: each decides for itself whether it has anything to animate, so one may open a cover
while the other lands its share at once. One display is that with a list of one. Two consequences are worth
recognising: a window that changed displays appears in one side of the difference only, so no displacement is
seeded for it and both covers simply draw it where their own strip says it belongs; and an address changing
displays is read as **each screen's own** in the before-geometry, which is invariant 4's implementation — the
hand-over is two independent workspace switches, and the destination's is a slide *in* from one screen away,
which it can only be if the geometry it is leaving already places it there — at the scroll the address is
travelling with, since a strip a display does not yet show is placed at its remembered offset and a memory
written after the snapshot puts a sideways term into a slide that is vertical. A display the edit leaves
framing nothing — the one a window was sent away from, focus having gone with it — **comes to rest inside its
strip** (`restingOffset`), since a strip that lost a column can leave its viewport past the end, and the reals
are placed where it rests; the acting display keeps its own rule, which clamps once the motion is over.

### Layout

`Layout` is ONE workspace's arrangement: columns → windows, a `Kind`, and the target geometry the two resolve
to. It exposes **four structural editing primitives** — `moveColumn`, `moveWindowWithinColumn`,
`move(window:toColumn:at:)`, `extract(window:toNewColumnAt:)`. Twelve command cases compose out of them.
**Each is atomic over the invariants**, and that is what chose the set: "non-empty columns" and "no duplicate
windows" cannot be maintained by a reducer composing "remove from column" then "insert column", because the
state between the two calls is invalid.

The decision tree lives in the reducer beside `handleFocus`, which already makes the distinction: _alone in its
column ⇒ the column moves or consumes; with stackmates ⇒ it pops out._

**The structure is layout-independent and the geometry is not.** The columns, the ids, the width and height
intents, `reconcile`, `adopt`, `remove` and all four primitives are the same under either kind; what switches
is `naturalFrames`, and everything else composes from it and `visibleWindowIds`. `strip` resolves through
`Strip`, an infinite ribbon of columns pulled into the viewport at a scroll offset; `stack` resolves through
`Stack`, a diagonal cascade over the content area. `Column` was already the geometry *inside* one column, so
this is that split one container out.

**The kind is a stored field on `Layout`, and that is the whole of the state change.** Not on
`LayoutMetrics`, which is a *display's* — a display owns many workspaces while showing one, so a
metrics-borne kind would lay every parked workspace out in the shown one's arrangement. Not a `protocol`
existential either: `State` is `Equatable + Codable + Sendable` end to end and replay depends on it, and two
implementations neither of which anyone outside `EmiraCore` can add buy nothing for an `any`. Storing it here
reaches every call site for free — `Workspaces[name]` carries it, `StripPlacement` carries it, the state dump
serialises it — and not one existing signature changed.

**`Stack` is `Strip`'s counterpart, and it holds no state at all.** `n` equal tiles staggered down and right
from the content area's top-left, sized as the region less the whole spread, so a tile's size is a function
of `n` and an arrival or a departure resizes every window on the workspace. Two floors bound the compression
and both are live at once: below `minimumSize` the stagger gives way first, and it stops at
`minimumStagger` — `WindowRegistry` binds uniquely within `Tolerance.identity` and every tile here is the same
size, so two tiles closer than that are two windows nothing can tell apart. It is deliberately **not**
`Cascade`, which answers a different question (rescue every parked window into one readable pile before the
daemon dies) and shares only the word and a stagger.

**A cascade reads through the column partition to the flat window list and never writes to it.** So switching
to `stack` and back finds the columns and their widths exactly as they were, and no width intent is ever
touched — the one thing `setKind` lifts is a `solo` fullscreen, which is the strip's own rule and would
otherwise stand as one tile covering a cascade with nothing to lift it. A window moved between two workspaces
in different kinds carries a width nothing there reads and finds it again on the way back, which is better
than dropping it.

**What the verbs mean, per kind.** Everything not listed is identical under both — `float`, `pin`,
`focus-pinned`, every workspace and monitor verb, and the window rules, all of which are about being *off* a
workspace or about *which* one.

| Verb / setting | `strip` | `stack` |
| --- | --- | --- |
| `focus left/up` | previous column / up the column | previous slot along the diagonal |
| `focus right/down` | next column / down the column | next slot along the diagonal |
| `move-window *` | reorder the column / pop out | mirrors focus — swap with the neighbouring slot |
| `consume-or-expel *` | merge / split columns | **inert** — a slot holds one window |
| `cycle-width` · `grow` · `shrink` | the column's width | **inert** — tile size is a function of `n` |
| `cycle-height` | the window's height in its column | **inert** |
| `center-column` | scrolls to centre | **inert** — nothing scrolls |
| `fullscreen` | the column takes the strip's width | the tile takes the whole region |
| trackpad scroll | drives the viewport | **inert** — no cover is opened for it |
| `[focus] follows-mouse` · `[mouse] follows-focus` | as documented | **inert** (see *Focus policy*) |
| `[layout] interactive-resize` | adopts a hand-drawn size | **inert** — the drag reverts |
| `[layout] resize-detent` · `center-focused-column` · `width-presets` · `height-presets` | as documented | **inert** |

**Most of that is degeneration rather than branching.** A cascade's scroll answers are the constant `0` —
`clampScrollOffset`, `scrollOffsetToReveal/Center`, `magnetScrollOffset`, `resizeDetent → nil` — so
`driveTrackpadScroll` clamps through the layout and comes back where it started, `reveal` and `scrollReveal`
compute `end == start` and take their existing *already in view → snap, no cover* exits, and `restingOffset`
answers the offset the viewport already has. The branches that remain are the places the two genuinely
disagree: focus and `move-window` walk a diagonal rather than two axes, the inert verbs guard, the two
pointer dials decline, and a trackpad gesture opens no cover for a viewport it cannot move.

**A layout change is a structural edit in `finishStructuralEdit`'s exact sense.** Before and after are two
different arrangements with no number to interpolate, which is precisely what the per-window displacement
already animates — so `layout stack` needs no new `Effect`, no new `Event`, no new animated quantity and no
new transition machinery. It rides the cover it already has, with no `mover`, because every tile is
travelling.

**Three areas, and every geometry query picks one.** `LayoutMetrics.nominalArea` is the working area inset
by the outer gaps; `contentArea` is that minus each pin's band and the column gap beside it; `screenArea` is
the working area up to each pin's own edge. With nothing pinned the second is the first and the third is
`workingArea`, which is every display on the ordinary desktop.

- **Nominal** is what a proportion is a share of: `widthExtent`, the preset ladder, and a `grow N%` step.
  A pin does not enter it, which is the whole of *pinning re-proportions nothing*.
- **Logical** (`contentArea`) is where the strip lives: column 0 starts at its left edge, every scroll target
  frames against it, the width ceilings are its width, and every column width is squeezed into it
  (`LayoutMetrics.squeezed`) — `fullscreen`, the whole nominal width, filling it exactly.
- **Physical** (`screenArea`) is what is on screen for the strip: `visibleWindowIds` (less the peeks, the
  reducer's `setFrame`-vs-`park` switch, `placedWindowIds`), the capture scope, and the sweep. The park lot
  still hugs `workingArea`'s corner — a lot inset by the outer gap would poke a nub a margin's width in.

Asking `visibleWindowIds` of the _logical_ viewport parks any column whose leading edge sits in the margin —
enforcing the margin by teleporting windows out of it, which is the clipping this design exists to avoid, and it
pops the cross-fade because the presentation plane draws that column from geometry that never parks.

**A pin band is a strut and an outer gap is not**, and the arithmetic being identical is the trap in both
directions. The strip never crosses a band: a layer sliding into one would be drawn over the pin's own
photograph in the captured base, which reads as a column sliding over it — so the band is the layout's edge,
and the cover's is the pin's own silhouette inside it (§6, *Pinning*).

**An outer gap is not a strut**, and the arithmetic being identical is the trap. A strut is **forbidden ground**
— no managed window is ever inside it, tiled or parked, which is what licenses the strut-inset cover. An outer
gap is **empty at rest and crossed in motion**, and the cover clips, so a strut-shaped outer gap would cut every
layer off at the margin and a window would pop into being instead of sliding through.

**Width resolution is a stack**: `fullscreen` shadows an explicit `widthOverride` (from `grow`/`shrink`, or from
a hand resize) shadows a preset index (from `cycle-width`). Because it shadows rather than replaces, the width
underneath needs no memory and no restore policy. Percentages are of the **working area**, not of the column's
own width, so `grow`/`shrink` are exact inverses.

**A pin squeezes what the stack resolves to, and nothing writes the squeeze back.** Under the stack sits
`LayoutMetrics.squeezed`: a width that fits beside the pins is itself, one that does not is cut to the clear
width, and overflow the intent asked for (`width-presets = [1.5]`) is kept. It is read off the bands on every
resolution, so a column that leaves a pinned display, or a pin released, has its width back with nothing to
restore. The cost is that every writer measuring a width on screen — `grow`/`shrink`, the hand-resize adoption,
the width a column lends the pin it becomes — stores `unsqueezed` instead, the inverse: across the flat part,
where everything from the clear width to the screen's lands alike, it keeps the width the column already asks
for. A `shrink` goes below the flat part and is the width from then on. `cycle-width` passes over a rung that
resolves to the width the column already has, which a squeeze makes common: beside a ½ pin, every rung from ½ up
is the same 50%.

**Two things raise the top of that stack, and `Fullscreen.Origin` is which.** `asked` is the verb, and it is
the one size-changing verb a cascade keeps — *zoom in on this one*, a shadow over a derived size, with
`Fullscreen.plain` as the record since there is nothing to expel and nothing to scroll back to. `solo` is the
strip's own rule that a strip holding exactly one window gives it the whole strip (`layout.fullscreen-when-alone`, on by
default). Only a `solo` record is lifted when the strip gains company, so the verb still means what it meant.
`Layout.applySoloFullscreen` is the whole policy, and it is a **seed**: it runs at the four sites where a strip's
population moves — `arriveOnLayout`, `departFromLayout`, `moveToWorkspace`, `arriveOnWorkspace` — plus
`handleSetLayout`, where a workspace becoming a strip again makes the rule's premise live, and nowhere else,
so a width verb's answer on a lone window stands until the next arrival or departure. Each site names the strips
it touched rather than walking all 36, because `arriveOnWorkspace` puts a rule-assigned newcomer on the strip in
view for one statement before moving it off, and a pass there would read that transient as company. It runs
*before* the new geometry is read, so an incumbent's shrink rides the arrival's own cover, and *after* `seedWidth`,
which is what makes the precedence uniform: **a seed chooses the rung and a verb clears the shadow**. The ladder,
a window rule's `width` and the launch scan's `keepExistingWidth` are one kind of thing under that line and none
is exempt — reversed, `setWidthOverride` would clear the shadow and every seeded column would be, which is a
statement about the width stack rather than about arriving. `configChanged` is the one pass over every
materialized strip.

**A proportion is a share of the extent _and_ of the gap it is laid out with** — `Extent { span, gap }`, and the
two never travel apart, which is the whole reason it is a type rather than two arguments. `n` tiles have `n − 1`
gaps between them, so a tile takes its share of the span widened by one gap and pays one gap back:
`(span + gap)·p − gap`. Proportions summing to 1 then fill the span exactly, however they partition it and into
however many pieces — the `n` gaps the tiles pay and the `n − 1` between them cancel down to the one folded in.
Charging the gaps on top of a full share instead leaves any such run `(n − 1) · gap` too long, which on the
strip is a viewport that scrolls by a gap and a last column with its outer margin eaten.

Three consequences worth stating, because each is the sort of thing a reader checks the formula against:

- **`p = 1` is still the whole span**, gap or no — one tile pays a gap it also had folded in. `fullscreen`
  resolves through this, so it cannot drift a gap away from `width-presets = [1.0]`.
- **`column-gap` is not only spacing.** Raising it narrows every proportional column, because the gap is part of
  what the proportion is a share of. A reload therefore re-places columns a pure spacing change would not have.
- **At `gap = 0` the fold vanishes**, so a zero-gap layout is the plain share it always was.

`Extent` has an inverse, `proportion(of:)`, for the callers that record a resolved size back as an intent
(`grow`/`shrink` at a `.percent`, a hand resize on either axis, and the settings preview's mirror of them). It is
stated beside the formula it inverts so the two cannot drift, and answers `nil` at a zero extent — every share of
nothing is nothing — which is the one guard those callers need rather than each carrying its own.

**Height resolves the same way, one container over**: a `heightOverride` (a hand resize) shadows a preset index
(`cycle-height`) shadows **auto**, which shares the column's leftover height with the other autos. Both rungs
are `Workspaces`' rather than the column's, keyed by `WindowId`, so a window carries its height through the four
structural edits and across a workspace. `LayoutMetrics.heightIntent(of:)` is the one place the stack resolves,
for the reason `Layout.resolvedWidth` is on the other axis. `Column` builds its own vertical `Extent` from the
column box and `window-gap`, which is what keeps the two rungs consistent: **auto** already shares what is left
_after_ the gaps, so a window pinned to the proportion it would have been given comes out the same height.

**What an app answered is a fact the geometry consults** — `World.corrections`, one `SizeCorrection
{ wanted, actual }` per window, keyed on the _question_ rather than stored as a `minWidth`, so a refusal at one
preset cannot ratchet every other preset forever. Corrections ride in `LayoutMetrics`, which is the load-bearing
placement: every geometry entry point already takes `metrics`, so a call site cannot forget one — and it must
reach all of them, or `targetFrames` and the visibility/sweep/scroll queries accumulate different left edges.

`World.parkFloors` is the same shape on the park path, and deliberately separate: a park answer says nothing
about _size_ (a window refuses at a sliver what it accepts in view) and one thing about the window's _chrome_.

`World.refusedFrames` is the third, and the only one that teaches the geometry nothing: an app that takes the
size and not the place has stated no bound, so there is nothing for `LayoutMetrics` to carry. What it records is
that the question has been asked and answered, which is what stops `windowSelfPlaced` asking it again — keyed on
the frame, like a `SizeCorrection` is keyed on the question, so the next frame the layout wants is asked afresh.

**A window that places itself is answered when it stops.** A frame change with no hand near it is an app
moving its own window — leaving fullscreen, restoring a remembered size — and the strip's answer is the same
re-place `dragEnded` makes, once the reports go quiet (`Event.windowSelfPlaced`, `WorldWatcher.stillnessQuiet`).
Nothing is learned from it: a rectangle nobody drew is not intent, so the layout is unchanged and only the
window moves. Waiting is what makes it one write rather than a fight — an app animating its own size reports at
the refresh rate, and re-placing under each frame would write the layout over an animation still running.

**Our own writes are not a window placing itself** (`FrameWrites`). An app posts its move reports while it
applies a set, and they reach the watcher while that set's lane job is still running; the executor reads back
where every write landed, so a report for a window whose write is still out is dropped — no read, no
stillness wait, no placement pass that writes nothing — and the landing's frame is what the registry keeps.
Measured on a 5K desktop, 43 of 44 reports over nine commands were echoes caught this way. A report after the
landing is read as ever: that is the app moving itself afterwards. **The landing is read for what its echoes
would have been** (`FrameWrites.onLanded` → `WorldWatcher.landed`): a window that goes into full screen under
a write may show it in that frame and nowhere else.

**There is one `ParkingLot` for the whole desktop, and the display arrangement picks it.** A nub is the corner
of a window whose body hangs off the bottom right of the lot, so a screen sitting beyond that corner catches
the body — the window is not parked, it is in view on another display. `ParkingLot.init(among:)` ranks the
displays: it `clears` every one of them (nothing ends right of the nub's left edge that is not entirely above
the lot), then macOS calls it **main** (a nub is a grab handle, so it belongs on the screen the user is on),
then its corner is furthest bottom-right. The lot rides in `LayoutMetrics` beside the corrections, so every
display's metrics carry the same one and no call site can form a second opinion — which is also what makes
the ordinal run's single cursor unconditional. A learned park floor is measured from the lot's own bottom edge
rather than from the window's display, or a window parked on the far screen states a floor that is nonsense.

**A window is drawn on one display: the one holding the largest share of it** (`Neighbourhood`), and the
rest of it is drawn nowhere. It rides in `LayoutMetrics` beside the lot, for the lot's reason. So a column
hanging off a screen's edge is drawn there, cut at the edge, while more of it is on that screen than beyond;
past that point, with another display beyond, it would be drawn whole on the neighbour. `Layout.peekingFrames`
names those columns, `targetFrames` parks them, and the placement pass records them as peeks (*Peeks*).
Strictly more of the window here, since a tie is macOS's to break; a mirror is not a neighbour.

**A window resized by its own handle keeps that size, and `Drag` is the whole of what makes that safe.** AX
reports a resize identically whoever asked for it and our own placements provoke one every time, so a frame
change is evidence only while the **button is down** — and only for the **first** window to move in that
interval, since a placement pass mid-drag writes the stackmates and an app clamping one of those reports a frame
change with the button still down. That window is latched whether it tiles or not, because the veil lifts for
any window in the hand (*Scrims*); what adoption then asks, under `interactive-resize`, is which container holds
the size it drew — a column, a pin's band, or neither, which is where a drag reverts. A hand draws a size while
it is holding the window, so the release (`Event.dragReleased`) ends the interval even though
`dragEnded` comes later: what the wait between them is for is the subject's frames finishing, not a new subject.
Without that an app resizing itself just after a click lands inside the bracket, and a self-animated one is
adopted at a size it was only passing through. The observed size is taken as the intent directly rather than as
a delta, which is also what makes it total over a window that was already refusing its target. Three
consequences:

- **Adoption is on release, not live.** The truth plane is the app's main thread, so re-tiling under every
  intermediate frame would trade writes with the drag at the rate of the slowest app in the column — and none of
  it is maskable, since a cover over the window being dragged hides the one thing the user is looking at. This is
  the one motion deliberately outside the transition machinery.
- **The release is not the mouse-up**, and cannot be. The app is still draining the resize when the button comes
  up: the window is not yet the size it was dragged to, and neither AX nor the window server can say what that
  size will be, because nothing has decided it. So `Event.dragEnded` arrives once the window stops moving rather
  than when the button does (`WorldWatcher.beginSettle`), and the adoption reads a `World` that has caught up.
  Nothing is written while that wait is open, so the reports it waits on carry no echoes of our own.
- **A drag of the _left_ edge moves the viewport by the width delta.** The strip accumulates left to right, so a
  column grows rightward whichever edge is pulled; letting the offset take the difference is what puts the moving
  edge back under the pointer, and it costs nothing — the offset is already the one authority on where the strip
  is looked at.
- **A height drag sends the neighbour on that edge back to auto**, which is what makes it a divider rather than a
  window growing into its stackmates. Without it a column whose windows are every one of them pinned has nobody
  to hand the difference to, and repeated drags walk the last window off the bottom of the screen.
- **What is recorded is a proportion, not the points measured.** A hand draws a rectangle on one screen and the
  workspace it drew on is portable, so the intent is a share of the extent it was drawn against — of the content
  area for a width, of the column box for a height. Both adoptions are already clamped to their extent, so a drag
  at or past an edge lands on it exactly and resolves to `.proportion(1.0)`: "full" is a number the clamp
  produces rather than a case anything recognizes. The auto rung has always divided the leftover, so this was the
  one rung that did not follow a display, and a whole stack keeps its shares across one once it does. `grow
  100px` still leaves points — the typed unit is the user's, and only a drag carries none of its own.

"They cannot comply" needs almost nothing new: a stackmate that will not be that narrow is `resolvedWidth`'s
`max`, a stackmate that will not be that short is the water-fill's floor, and both learn through the same
`SizeCorrection` round trip an explicit `grow` uses. `Engine.minimumWindowHeight` is the backstop beside
`minimumColumnWidth` — not the real bound, just what keeps a drag from subscribing a column past its own height
before any app has been asked. A drag that only _moved_ the window on its own display is still reverted:
reading one as _insert here_ is a different feature, and until it exists taking the window back is the honest
answer.

**A drop on another display is answered, because it names a screen and that is enough** (`dropAcrossDisplays`).
It is `move-to-monitor-and-focus` to the display the window is drawn on when it is put down — what that screen
is showing, beside what it last focused — and the move travels from where the hand left it, the snapshot taking
the window at its dropped frame exactly as an arrival is taken at the one it opened at. **A carried window drew
no size** (`carried`): a resize holds an edge, or two at a corner, and moves nothing else, so an axis that moved
without resizing, or resized with neither edge held, is a window carried — against where it stood when the hand
took it (`Drag.subject`'s `from`), not where the strip wants it, since an app that refused its position would
otherwise read as carried under every resize. It matters because macOS fits a window dropped on a smaller
display to that display, and that size would otherwise be adopted as one the user drew.

**Ids are never reused.** `WindowId`, `ColumnId`, `LayerId` are minted once and retired; a dead window's cache
entry is unreachable rather than wrong, and a `Fullscreen` record naming a vanished `ColumnId` is simply not
applied. Staleness is unrepresentable rather than detected. New `ColumnId`s are minted **only inside `Layout`**,
from one allocator shared by all 36 strips — a re-issued id is the key `Motion.columnWidths` and the cover's
animation identity hang on.

### Workspaces

36 addresses in **key** order (`1`–`9`, `0`, then `a`–`z`), a fixed named domain rather than minted tokens.
The addresses on screen tile; the rest are parked in full. Nothing persists across restart.

**Which strip is on screen is not a fact this container holds.** A workspace is shown because a _monitor_
shows it, so every query that turns on the difference between the strip in view and the parked remainder
takes the shown address as an argument. That is what keeps `Workspaces` a pure structure joined to the
displays by a name, rather than a second opinion about which display is looking at what.

- **A switch is `Monitors.show` plus `Workspaces.materialize` plus a placement pass.** "Everything not shown
  is parked" was already what `targetFrames` meant, so the verbs needed no new `Effect` and nothing in
  `EmiraShell`. What they needed was _memory_: each strip's scroll offset and last-focused window. Neither
  container can do the other's half of a switch, which is the join working.
- **The supply is per display; the lot and the park run are not.** `targetFrames` and `uncorrectedSizes` take
  a `StripPlacement` per materialized address — the metrics it is laid out against, and, for an address on
  screen, the offset its display's viewport is at — so each screen tiles its own strip and every other strip
  parks. `State.placements()` is where `Monitors` and `Motion` are joined into that list, which is what lets
  this container lay out a desktop of several displays without knowing displays exist. Where they park is
  **one lot for the whole desktop** (`ParkingLot`), so the **ordinals are one run across it**, as a cursor:
  a cursor per strip would give two windows the same nub and break the identity join and the no-overlap
  invariant silently. The run and the placement walk take the same list, so there is one answer to what is on
  screen rather than two that agree by coincidence.
- **The vertical term is a _sign_, not a distance** (`Workspaces.verticalOffset`): every off-screen workspace
  sits exactly one screen away, so `1 → z` animates the same screen as `1 → 2`. Presentation-plane only — on the
  truth plane an off-workspace window is simply parked. It is the **slide's** term: a pinch draws no workspace
  a screen away, but every one it still shows where it stands (§6, the fifth animated quantity).
- **The cross-strip move is one call**, because the decomposition passes through a state with a window on _no_
  strip, where a placement pass landing in between leaves a real window wherever it happens to be. Internal,
  so `State.move` is the only way in — see the joins in §6.
- **Membership and stacking are two queries.** `allWindowIds` answers which windows exist, in name order;
  `windowIds(inPlacementOrder:)` answers what stacks over what, the shown addresses first. One order served
  both while there was one screen looking at one strip.
- **`layout.default` is held here, not passed at each materialisation.** Six sites can be the first to
  touch an address — `materialize`, `reconcile`, both initialisers and all three subscript setters — and
  "an address never materialized answers as an empty workspace" is true in *one* place, which is the whole
  reason nothing branches on whether a workspace exists. So `Workspaces.defaultKind` is the layout a fresh
  one takes, written by `configChanged`. It is a **seed and not a leash**, exactly as a window rule is: a
  workspace already in existence keeps the kind it has, and the verb is what moves it.
- **`naturalFrames` answers for one display's strips**, since it is what a cover draws: the address that
  screen shows, plus the ones it owns sliding a screen above and below. A strip another display holds is
  drawn by that display's cover, at its metrics and its offset.

### Monitors

Displays as **containers of workspaces**: a workspace lives on exactly one monitor, and a verb naming a
workspace works whichever monitor holds it. Its own container beside `Workspaces`, joined to it by a
`WorkspaceName` exactly as `World` and `Workspaces` are joined by a `WindowId`. Geometry is _not_ here —
`World.monitors` holds each display's frame, struts, name and whether macOS calls it **main**, because those
are what observation refreshes — and keeping the last there is also what lets `setMonitors` read the
*previous* main before folding the new report over it, rather than remembering one separately.
`State.metrics(of:)` is where the two meet, and where a `[[display]]` block naming the display applies (§9).

Four invariants, the first two kept structurally rather than checked:

1. **A monitor always shows exactly one address, and showing it claims it.** `show` is the only way to move
   `shown`, and it moves `owned` with it — including for the _loser_ of a claim, which takes an address it
   can have in the same call. "A monitor with no workspaces" is unrepresentable; the honest state is a
   monitor showing an _empty_ workspace, which every verb already handles.

   What the loser can take is a three-rung ladder, **nearest first**: the occupied addresses it still
   holds, then anything it holds or nobody holds, then one another display holds but is **not showing**.
   Rung 1 is why a display losing its screen lands on windows it already has rather than on an address it
   passed through once. Rung 3 is what makes the invariant hold, because `show` claims and never releases
   — the acting monitor accumulates every address it has ever shown, so two displays and enough switching
   exhaust the unassigned set long before the 36 addresses run out. Taking an address its owner is not
   looking at costs that owner nothing it can see, so no repair cascades from it. Only every address being
   _on a screen_ leaves nothing to take, and that needs 37 displays.

   "Nearest" is `WorkspaceName` distance from the address being left, **forward winning ties** — `next`'s
   own bias, so a display losing `5` lands on `7` rather than on `3`.
2. **Materialized ⇒ assigned**, and kept where it can break rather than repaired later. Two mutators hold
   it: `show` claims what a display shows, `assign` claims what a verb only _materializes_ — `State.move`
   is the join, since `Workspaces.move` gives an address a strip and cannot know about displays. An
   address some display already holds keeps it, which is what lets a window sent to one travel to
   whichever screen that is. `reconcile` still repairs what neither saw: orphans from a departed display
   land on the first survivor, and an address that lost its strip is dropped unless it is being shown.
3. **`focused` is stored, not derived from `World.focusedWindow`.** A monitor showing an empty workspace has
   no AX target, and emira's focus must still be able to sit there — which is what makes the next window
   spawn land on it, for free, through the unchanged newcomer rule.
4. **A display's assignments outlive the display being gone.** Sleep, lock, clamshell and KVM switches produce
   transient zero- and one-display states, and dropping the desktop's arrangement on each would scramble it
   every lid close. Two records carry it, and they answer different questions: `unattached` is what the
   desktop is showing while **nothing** is attached, which has to be total; `detached` is what each departed
   display held, keyed by the id it will come back as, which only has to be right. A survivor owns those
   addresses meanwhile — the memory is never an authority — and **a returning id takes them back**,
   dispossessing whoever adopted them exactly as a `show` would, with the same repair behind it.

   Where the two meet, **the adoption outranks the reclaim**: the first display back from a zero-display
   state shows `unattached.shown` rather than its own memory, because what the user was *looking at*
   outranks what that particular screen happened to be showing, and every display departing into that state
   leaves a memory behind — so a reclaim that always won would mean the address `unattached` exists to
   choose never survives the lid close it exists for. A display whose address it really was takes it back in
   the same pass.

**Two rules decide what a reconfiguration leaves on screen, and they are deliberately not one rule.**

- **The main display carries the user's workspace** (`State.followMainDisplay`). macOS reports `SET-MAIN` in
  the same flag word as the `added`/`removed` that caused it, so the role and the hardware move in one
  report and there is no window in which they disagree. It fires **only when the user was on the display
  that held the role** — the rule is _from one main to another main_, and a menu bar arriving on a screen
  nobody is working on says nothing about the screen they are. The pair **trade** (`Monitors.exchange`)
  rather than the loser falling back, so a dock cannot strand the strip the other screen was on; a departed
  old main has nothing to trade with and takes the plain `show`. Silent with no previous main, which is boot
  and the far side of a zero-display gap, where `unattached`'s adoption already answers.
- **A reconfiguration may not leave focus on a strip nobody is showing** (`Engine.revealAcrossDisplays`).
  Total where the first is narrow, and what covers a display departing that never held the role: the
  survivor takes its addresses as `owned`, which parks them, so without this the strip the user was working
  on goes to a nub. The same switch a Cmd-Tab across workspaces gets, snapped via the empty before-geometry.
  Silent with **no display attached** — nothing is visible, and `unattached` is the sole authority there.

**A viewport does not survive its display; the address it was showing does.** A reconfiguration is a workspace
switch on every screen at once — each may come out showing a different address — so it runs the same two halves
a switch does: every display banks its scroll against the address it is showing before the containers move, and
every display resumes at the memory of whatever it shows afterwards. Banked at the scroll's **target**, since
the same report takes every cover down and `closeTransition` snaps each viewport to exactly that. A display
whose address did not change reads back the number it just wrote, so the ordinary reconfiguration is an
identity, and the whole thing is skipped for a report that changes nothing — re-seating a viewport there would
freeze a spring mid-travel, for the reason closing a cover there would write the truth plane onto bare glass.

`Monitors.shown` is **total**, including with no display attached: every verb reads `State.layout`, so a `nil`
there would be a crash at boot rather than the no-op `metrics()` already gives.

**Resolving a reference is where the two containers decide together**, and both halves live on `State`:

- **`WorkspaceRef` — absolute is global, relative is per-monitor.** A name goes wherever the workspace
  lives, switching displays if that is where it is; `next` and its kin stay inside `Monitors.reachable`,
  which is the acting monitor's addresses plus every address no display holds. The monitor is the container,
  and cycling should not leave it. Strictly a generalization: on one display that set is all 36 addresses.
- **`MonitorRef` — index, direction, or a step along the enumeration**, and **it clamps rather than
  wrapping**, exactly as `WorkspaceRef` does: a ref with nowhere to go answers the acting monitor, which
  every verb reads as the no-op it is. A direction is spatial — the nearest display whose frame centre lies
  in that half-plane, by distance along the direction's own axis, tie-broken on the cross axis and then on
  enumeration order — so `focus-monitor down` finds the display *under* this one even when it sorts after
  the one beside it. The desktop has an edge where the strip does not, which is why nothing that way is
  silence rather than a wrap.

### Focus policy

- `[focus] system-events` — `respect` / `on-screen` / `ignore`: which focus changes emira did not cause it
  honours. A refusal is one `.restoreFocus` effect restoring the focus the core already believed in — or
  `.focusNothing`, where that belief is nothing, as on an empty workspace — and **no state change at all** —
  no reveal, no switch, no cover. Two things are always admitted: our own echo (marked
  `.ours` by `FocusIntent`), and a `nil` report. **The correction is the one focus that asks permission.**
  The report it answers may be an app *surrendering* focus rather than another app taking it, and forcing a
  surrendering app forward undoes the quit or the ⌘H that caused it — so `AXWindowWriter.restoreFocus` goes
  out only while the window can still hold focus, which it asks of LaunchServices and the window server and
  never of AX (`PRINCIPLES.md` §5). It asks **around its own write, twice**: before `makeKey`, which alone
  brings a hidden app back, and again in that write's completion, because the answer arrives a few
  milliseconds after the report and the lane round trip is what carries the question past it.
- **Focus on nothing is held on nothing** (`Effect.focusNothing`). macOS moves the keyboard only onto a
  window, so a verb that leaves focus on nothing — a switch to an empty workspace, the last window sent away,
  a move onto a display showing one — would otherwise leave it on the window just left, parked or on another
  screen: keys typed into a window nobody can see, and an `open` or Dock click on its app that changes nothing
  because that app is already active. `settleFocusOnNothing` emits it when a **command** takes focus from a
  window to nothing, and only then. A departure is macOS's to answer: a close hands the keyboard to the app's
  next window, and a quit or ⌘H — which reach the core as the same departures — to another app whose report
  is already on its way, which a sink landing after it would leave the core arguing with. A `nil` report is
  focus already on something emira does not manage. It waits behind a pin's gate like any focus (*Pinning*).
- `[focus] follows-mouse` — the only focus source that can chase itself, because **here focus scrolls**. Two
  rules stop the runaway and neither is an optimisation: it fires on **pointer motion only, never window
  motion** (that is the termination argument), and it is **suspended while a cover is up** while still
  _tracking_, so a cover coming down leaves the baseline under the hand rather than reporting a phantom crossing.
  **The acting monitor comes with the pointer**: a hand crossing onto a window on another screen is the user
  moving there, and leaving `Monitors.focused` behind would aim the next verb at the display just left and read
  the window against the wrong strip. Only onto a display already _showing_ that strip — the pointer had to
  reach the window somehow.
- `[mouse] follows-focus` — the pointer is owed a visit (`Pointer.pendingWarp`), and **it is paid the instant
  the arriving window's stand-in covers the point the cursor will land on** (`Engine.revealHasReached`). That
  is the earliest moment at which the cursor cannot arrive anywhere but on its own window, and the destination
  is known as soon as the reals teleport, so both numbers the gate reads exist for as long as a cover is up.
  Asked of the display holding the destination, since a cover on the other screen answers about neither;
  before that display's cover is up nothing has moved and the truth plane still names where the window _was_,
  so there is no destination to have reached.
- **The two pointer dials answer to the layout.** Both assume windows that are somewhere *distinct*, and a
  cascade puts every tile in one region with thin exposed bands — hovering would thrash focus across them
  and a warp would jitter the cursor inside the same rectangle on every focus change. So both go inert on a
  `stack` workspace, and **the guard is the reducer's**: a layout is per workspace and moves under the
  pointer, so the shell keeps its motion monitor installed and keeps reporting crossings, and the core drops
  them. `Event.pointerEntered` is a fact and `[focus] follows-mouse` is policy — §3's model case, and the
  same split that leaves the trackpad tap installed while the gesture goes inert by arithmetic.
  `applyEnvironment` is the wrong place for it too: that clamps a setting against a *capability*, once, and
  a layout is neither.
- **Focus off a workspace is an entry condition, not a dead end.** A focus command with no column to start
  from re-enters at the near end: `right` at the leftmost column, `left` at the rightmost. On a cascade
  `left`/`up` enter at the deepest slot and `right`/`down` at the shallowest, which is the same sentence
  read along a diagonal.
- **A pin is a virtual column outside the near end.** `focus left` at column 0 with a left pin lands on it;
  `focus right` off that pin re-enters where the user was working, else the near end. The other three
  directions from a pin go nowhere — the strip is one way and the display's own edge the other.
  `focus-pinned` cycles left, right, strip, skipping the sides that are empty.
- **Returning to the strip never moves it.** `Engine.layoutReentry` is the one expression for "which
  window does a pin hand focus back to", and two things read it: `enterLayout` moves focus there, and
  `restingOffset` frames the strip there the moment a window is pinned. A pin holds focus without holding
  a column, so without this the edit leaves the offset wherever it was and the return scrolls — a move
  nobody asked for and nobody can predict. A float is deliberately not this: emira does not place one, so
  re-framing would slide the strip under a window standing still.
- `Engine.tiledAnchor` — "where was the user working", used when focus rests on nothing. It reads
  `World.lastTiledFocus` rather than live focus, because an app focuses its brand-new window before emira has
  adopted it, so a `focusChanged(nil)` lands a moment _before_ the creation; anchoring on live focus passes a
  unit test and appends in reality every time.
- **A departure hands focus to the place it vacated** (`Engine.successor`): a surviving stackmate in the same
  column, else whichever column now stands at the departed one's index, else — for a window that was already
  off the strip, a float or a dialog — the **focus stack**, and only then `tiledAnchor` and the strip's front.
  The first two clauses are positional and a window with no column has neither, so the rest is the whole of
  its answer. **⌘H passes over its own app** (`Event.windowHidden`): it arrives a window at a time, and focus
  handed to a sibling still standing would unhide the app it is leaving with.

  **The stack is `World.focusedAt`, read as a stack rather than as an order** (`World.lastFocusedOnScreen`):
  the newest window the acting monitor is still showing. That is what makes a dialog closing return to
  whatever it opened out of *to any depth* — a picker over a settings window over the strip unwinds one step
  at a time — where `tiledAnchor` cannot, since by construction it only ever answers with a window that holds
  a column. Asked **on screen and on one display**, because a memory of a window in the Dock, scrolled away,
  or on another screen is not somewhere focus can be handed. `tiledAnchor` still answers behind it, for the
  strip place that has since scrolled out of view.

  It is reached from the other side too: **a strip emptied of its last column hands focus to a float standing
  in the open**, which is the only thing left to focus. `move-to-monitor` staying behind is the one departure
  that does not consult it — the placement pass is what retires the moved window from `placedOnScreen`, so
  until it runs the newest thing on screen is the window just sent away.
- **`World.focusedAt` is the stacking order**, and it is the third thing focus is recorded for. macOS
  stacks by what was focused last — an app's activation lifts all of its windows above every other app's,
  and within an app the newest focus is on top — so a counter written on every focus change reconstructs
  the order without asking the window server, whose own answer costs a `CGWindowListCopyWindowInfo` that
  blocks for as long as another app's animation runs. Where the reconstruction is wrong about a float the
  window server's own reading corrects it, off the main thread (`Event.stackRead`, *Hoisting*). Written only when focus actually *moves*: re-asserting
  it onto the window that already has it raises nothing, and our own echo is exactly that.

  **An arrival off the strip writes it without a focus** (`World.noteActivation`, from `windowCreated`).
  Every other way to the top is a focus change emira either made or was told about; a window it does not
  place is neither, since emira focuses only what it places and the app's own report about a window still
  being bound resolves to `nil`. With no rank a fresh float sits under every window of its own app, which
  is hoisting's third rule, so its picture goes up the instant it opens. Only the stacking half is
  written — the taxonomy floats every dialog and popover, and most take no focus — and only for a window
  that arrives **on screen**: one arriving into the Dock or under a hidden app is on top of nothing.
- **`World.lastTiledFocus` is a place, not a window that once held focus.** It is dropped the moment its
  window leaves the strip (`pruneTiledFocus`, on destroy, float, minimize and `Cmd-H`) and moved onto the
  place a departing window vacated (`noteTiledFocus`, from `departFromLayout`, which is the only moment the
  vacated column and index are still known). Without both halves the memory dangles on a window that has
  floated away, and the departure clause above has nothing to reach for.

### Window rules

Pure predicates over an arriving window at **first sight** (`Rules.swift`): `WindowRule` — seven AND'd
matchers → `RuleOutcome` (workspace / float / width). Matching rules apply top to bottom, later overriding
earlier, field by field.

The matchers come in two kinds. Five read the window's **own metadata** — app id and title, each exact or
regex, and `role`, the taxonomy's `WindowRole` before any rule overrides it — and nothing else on the desktop
can change their answer. `role` is how a user chooses a whole kind: hoisting is for floats by choice, and the
taxonomy's floats are macOS's, so a background app's dialog — a VPN's sign-in, an SSO prompt — is buried under
the work for good unless `role = "dialog"` with `float = true` makes it chosen. Two read its **relation to the desktop it
arrived on**, against the window it opened out of (`WindowArrival.Anchor`): `smaller-than-focused` matches when
both dimensions of the arriving frame are under that fraction of the anchor's, and `from-focused-app` when the
arriving app is the anchor's. That relation is the only signal for the small window an app opens beside the one
you were working in — a go-to-line prompt, a find sheet — since nothing emira can read identifies a dialog, and
a ratio measures how violently a column would have to distort it. Both fail rather than abstain with no anchor
to read: the first window on a workspace, and every window the launch scan adopted, where the anchor would be
whichever window the scan reached first rather than anything a user chose.

**An arrival has two anchors, and they answer different questions.** `Engine.tiledAnchor` answers "which
column does this open beside", so it insists on a column, and reads `World.lastTiledFocus`.
`Engine.arrivalAnchor` answers "what did this window open out of", which needs a window on screen and nothing
more, so it reads `World.lastFocus` — the same shelter from the transient `nil`, without the column. Sharing
the first would make the mechanism silent in exactly the states where a small window is most likely: a float
is never `lastTiledFocus`, so working in one leaves the ratio measured against a window the user left behind,
or against nothing at all.

All three actions are **seeds into somewhere the user can already reach**: `workspace` is the move
`move-to-workspace` performs, `float` writes the tri-state `Command.float` toggles, `width` is the override
`grow`/`shrink` set and `cycle-width` clears. Nothing here is a mode, which is why none of them needed state.
**A rule fires once and is never consulted again** — a window's workspace is _derived_ from the strip holding
it, so a standing rule would be a second authority over it.

Built-in taxonomy underneath: only `AXStandardWindow` tiles; dialogs/sheets/panels/popovers float;
a window adopted already in native full screen is excluded, and one that goes full screen later keeps its
column (`Event.windowFullScreen`, read of every frame filling a display the watcher learns, whether a report, a
write's landing or an adoption, since macOS announces neither edge and a strip that went on placing it would
rewrite it at the rate it reports); app chrome that merely happens to carry an `NSWindow` is declined
outright at the AX boundary and never reaches a rule at all; minimized and Cmd-H-hidden windows leave the
strip, animated out like a close.

**A window gone to the Dock or behind ⌘H is away, and comes back where it stood**
(`World.awayWindowIds` → `Workspaces.awayPlaces` → `Layout.rejoin`): to its own workspace, into its stack at
its row if that column outlived it, else beside the nearest window it stood by, at its column's width. A place
keeps the strip's order with the windows already away spliced in, so neighbours that left together come back
in their order whichever returns first. In view the return is an arrival; out of view the desktop follows it
only as far as the window the user is in — a Dock restore takes focus, and an unhide (`Event.windowUnhidden`)
leaves it to its app's own report, which can land before the return or after it.

**A window in native full screen is not away: it keeps its column** (`LayoutMetrics.fullScreen`). macOS draws it
on a Space of its own and animates it there and back, and that animation is the whole of the transition: nothing
on the desktop moves for it, so there is no cover. One would have nothing to hide, and everything it filmed would
be macOS mid-animation — the desktop not yet back, the window still laid out full screen. The set rides in the
metrics beside the lot, so every geometry query sees it: the column keeps its width, and nothing places, parks,
scopes, peeks or veils the window. It is still a member — focus can land on it, which takes the user to its
Space; a window opened meanwhile opens beside it; closing it closes its column. Its app restores the frame it
left, which is its slot, so coming back writes nothing unless the strip moved the column meanwhile. Shown the
desktop meanwhile, the user sees the slot empty, as macOS shows it without emira.

### Pinning

**A pinned window is one emira places and no strip holds** (`World.pins` → `LayoutMetrics.pins`). It sits at
an edge of one display, full height, and every workspace that display shows is laid out beside it. The record
is `World`'s beside `floating` because `participatesInTiling` has to read it and four things inside `World`
read *that*; the two are exclusive, stated in `setPin`/`setFloating`, because both mean *off the strip* and
two records of it would be two authorities on membership. Hoisting then excludes a pin for free — a hoist is
only ever a float **by choice**.

Three things follow, and each is somewhere the strip's own machinery had to be told a window can exist
outside it:

- **The placement pass gains a term.** `writeTruthPlane` walks strips, so nothing there reaches a pin; it is
  written from `metrics.pinFrames` and joins `placedOnScreen`, which is what keeps that record the whole
  desktop's rather than the strips'.
- **A pin is scoped into a cover exactly when its own frame moves** — pinned, released, or resized. A pin
  standing still stays in the captured base, behind the silhouette the cover is leaving clear, which is what keeps
  it *live*: filming it would freeze the one window on the screen meant not to be.
- **Its width is a column's width.** A pin seeds both of `ColumnLayout`'s lower rungs from the column it left
  and carries them, so `grow`, `shrink`, `cycle-width` and the window's own resize handle are its width control
  with nothing new behind them. `LayoutMetrics.pinWidth` is where the stack resolves and where the clamp lives,
  once — including over a hand-drawn width, which is recorded as the share it was drawn at and clamped on
  every read like any other. A band has no height rung, being full height, so a drawn height reverts.
- **The quit cascade rescues it.** `cascadeOrder` walks strips, so a pin is appended — a band is exactly as
  unsurvivable as a park slot once the daemon is gone, and for the same reason.

**The cover is cut to the pin's silhouette** (`Effect.setCoverClearing` → `Overlay.setClearing`). The core
names the pin *frames*; the shell rounds them with the radius the capture plane measured off the window's own
pixels and masks the cover with the display minus each one. A band would be one rectangle and therefore free
of a mask, but a pin is not a rectangle: the margin it stands in and the notches its rounding cuts are not the
pin, and leaving them open leaves the real desktop showing through them — a window whose destination overlaps
the pin teleports there the moment the cover is up, and appears in its corners while the cover is still
carrying that window's stand-in across the screen. So the cut is exact, and the cover draws everything outside
it: the raise stays pixel-identical there too, and a stand-in sliding under the pin goes on being the cover's
to draw right up to the rounding.

**What it costs is an offscreen composite over the whole cover**, for as long as one is up on a display with a
pin: a mask is priced by the bounds of the layer it is on rather than by the area it removes, so a notch costs
what a screen costs. Measured at about +70% of the GPU a pinned cover used to draw with — half the offscreen
pass, half rasterizing the band it no longer clips away — dropping no frames on the development display, and
nothing at all where nothing is pinned, since there is then no mask. A mask on the stand-in container alone
measures the same, so there is no cheaper place to put it; what is cheaper is not masking every transition,
which is the at-risk predicate the teleport fence below already carries. A radius nothing has measured falls back to a floor rather than a guess: cutting
inside the true rounding leaves the cover drawing a sliver of the pin's own corner out of the base, where the
pin is standing still and therefore identical, while cutting outside it leaves the desktop showing.

**The pin is held clear for the whole cross-fade, not until the session closes.** A cover keeps its
stand-ins until the fade completes, and the column that just scrolled off the strip's near end is at a
natural frame reaching right over the pin — held back by nothing but the cut. Growing the cover back
at `endTransition` uncuts it and draws that window over the pin for the length of the fade, which is
`Event.crossfadeDone`'s one job here. `Compositor` keeps the same decision, because a surface rebuilt
under it starts flush with its display while the core still believes a pin is clear.

**And the pin the cover leaves clear is a pin the cover does not hide**, which is the second fence on the
teleport. A real window whose *current* frame overlaps a pin is drawn over it from the instant the reals
move until its app answers — and emira may not re-level a foreign window, so focus is the only lever that
reorders across apps. So `Effect.confirmFocus` goes out in the same head batch as the captures, the shell
answers it from the window server (`PinFence` over `StackProbe`, bounded, reporting anyway on expiry), and
`Motion.mayPlace` holds the pass until both that and `coverOnScreen` have landed.

**What the window server is asked is an order, not a place, and only from the activation on.** The at-risk
windows ride on the effect and the pin must be stacked above each of them wherever they stand: most are
still on their way into the band, where a question about the band alone answers *clear* whatever the
order. And an app's windows rise on its own schedule after `activate()` returns, so `PinFence` reads
nothing until the writer has activated the pin's app — a read before it is the desktop as it was, and a
pin whose raise has not reached the glass loses it to the owed focus following too closely. The grace is
half of `hold-timeout`, counted from the request as that deadline is, so an activation that is superseded
or refused is waited out and the other half is left for the teleport to land: a session that times out
closes over reals still in flight, which is worse than a pin briefly under. The rest is what makes the
gate proportionate:

- **The trigger is the at-risk set**, not "a pin exists": `guardPins` asks which scoped windows sit over a
  live pin *or are about to*, read at the aimed offset. Both halves are needed and the second is the
  commoner — a column scrolling off the strip's near end is still in the clear area when the command lands.
  The answer is empty on the ordinary desktop and on every scroll past a pin nothing reaches, which is what
  keeps a foreign app from being flashed into the menu bar on every keystroke.
- **The ordering it buys outlasts the transition.** A near-end column genuinely overhangs the pin and no
  scroll position removes the overlap, so the pin has to *end up* above it. Activating the pin's app after
  whatever last activated the overhanging window, and the target's after that, leaves the order
  overhanging < pin < target — which is why the debt below is paid at the end rather than dropped.
- **The gate hangs on the teleport, not on the command.** An interrupting command retargets the open session
  exactly as it does today and the gate is re-read; nothing is queued and no event is deferred.
- **One pin is asked about at a time.** Two focus requests in flight supersede each other on `FocusIntent`'s
  record, so a batch asking about both would leave one un-raised. A retarget that sweeps in a window the ask
  on the wire did not name has the pin asked again once it lands, and `PinFence` holds one request per pin,
  the newest — `focusConfirmed` names only the window, so an older request's reading would answer the newer
  question. The teleport is edge-triggered on the gate opening, so a late duplicate answer cannot
  re-teleport and clear a landing wait still in flight.
- **The focus the command asked for is paid last**, because focusing the target is what puts its app back
  above the pin. `State.owedFocus` holds it rather than the session, since **every exit owes it** — a debt
  whose session has gone falls due at once, which is how that holds without being repeated at four teardown
  sites. Focus on nothing is a debt like any other, paid only while the core still focuses nothing. A gate speaks for **its own display alone**, and what holds a focus back and what releases it are
  one predicate (`Motion.isGatingFocus`): a pin yet to come forward, or a window still crossing the pin.
- **The fence's write is a stacking operation and not a focus.** Folded as one it would put the user on the
  pin for the length of the gate, and every verb that branches on `focusedWindow` would read them there.
  `World.noteActivation` is `setFocus`'s stacking half alone, and it is what records both activations the
  sequence orders — the pin's, and the debt's, which reasserts a focus the core already holds and so raises
  nothing the echo could report. Written where the order is decided, not where two apps' notifications land.

### Hoisting

**A float macOS has buried is drawn back over the desktop** (`State.hoistBindings` → `Effect.setHoists`).
emira cannot re-level a foreign window — `AXRaise` orders only within an app — so the answer is the
presentation plane's: the float's own pixels in a window of ours, standing where it stands, and a click on
that picture is `Event.hoistClicked`, which is `focus` + `raise` on the real one — a focus verb like any other,
written ahead of its echo, with the stacking half written even where focus does not move, since an app can
lift its main window over a dialog that keeps the keyboard. The panel is a **non-activating** panel: an
ordinary window of an inactive app activates that app on a click, and the daemon coming forward lands after,
or instead of, the activation the click asked for. Three rules decide the set, and each removes a way for the
picture to be a lie:

- **Only while something covers it.** A hoist cannot be dragged, resized, scrolled or hovered and its pixels
  stop at the moment they were taken, so the stand-in is confined to a window the user cannot see anyway. A
  float sitting in the open is `HoistState.standby` — its panel built and filmed, showing nothing — and stays
  real in every respect. **Standby is *on screen*, not "something could cover it"**: an overlap test would put
  a float in and out of the set every time the strip scrolled out from under it, paying a film each way for a
  picture nobody saw, where on screen is stable and costs one still per float.
- **Only what the user chose** (`World.isFloatedByChoice`) — an explicit `true` in the tri-state, never a
  role. The taxonomy floats every dialog, sheet and tool palette, and pinning a background app's palettes
  over the window you are typing in is not floating them. A rule matching on `role` writes that `true` for
  a whole kind, which is the user choosing it.
- **Only a window emira placed can bury one** (`World.placedOnScreen`). A float behind something emira never
  placed was not buried by emira, and hoisting it would be an opinion about somebody else's desktop.

**On screen means drawn** (`World.unshown`). A float its app has stopped drawing without closing it has no
pixels to stand in for, and a picture of it would take clicks for a window nobody can see — so it leaves the
set, and returns when the window server draws it again.

Ordering is `StackOrder`, lexicographic on `(app, window)` over `World.focusedAt`, and it reaches one step
further than the rule: a float above a hoisted one, overlapping it, is hoisted too, or the picture would be
drawn over a window genuinely in front of it. `settleHoists` re-derives the whole set as a post-pass and emits
only the difference, so a tick costs nothing.

**A hoist is decided on an AX report, checked against the window server, and comes down on the window
server's answer.** The order the set is derived from is reconstructed from focus reports, and two things make
it wrong with nothing coming to say so: an app holding a window over its own others whatever focus says (a
JVM lifts an owned dialog to the floating level over its frame), and a report that never arrives (a click
that raises a frame over a dialog keeping the keyboard posts none). So `HoistPanels` reads the stacking
(`StackProbe.windowsOver`, one `optionOnScreenOnly` list off the main thread) a moment after each burial, after
each click and activation (`WorldWatcher.onRestacked`), when a cover comes down, and every
`HoistPanels.auditInterval` while a float is on screen, and reports a disagreement — covered with nothing over
it, or standing by under something — as `Event.stackRead`. The core folds it with `World.noteActivation` on
the side that is wrong, and the set follows; rule 3 holds against the reading as against the record. Never
while a transition paints, never while a focus of ours is in flight (`FocusIntent.isQuiet`), and not at all
for a reading a newer set overtook: each of those is a reading behind the record, which would correct it
backwards.

`Event.focusChanged` says the app told us its focus moved, not that the raise has reached the glass, and the
two are far enough apart to see — so a released panel stops taking clicks, keeps its pixels, and asks
`StackProbe` until nothing foreign sits over the float. Only then does it conceal, over `HoistPanel.concealDuration`, which is not a cut
because the still was filmed while the window was behind and unfocused. **The fence is a delay, not a veto**:
`HoistPanels.releaseGrace` bounds it and expiry conceals anyway, since a shell keeping a picture the core had
dropped would be a second opinion about what is on the screen. `StackProbe` is asked off the main thread for
`Overlay.confirmPublished`'s reason — what is being waited out is another app's activation.

**Two photographs, and the second is the honest one.** A standby still is filmed while the float is in the
open, so it carries the window's focused styling and whatever it looked like before the user's last
interaction; the burial's own film is what the desktop just showed. The reveal paints the first and
cross-fades to the second — `CoverMode.immediate`'s trade in another place, a stand-in buying the instant and
its own capture overtaking it. Neither is live, and the frozen content is the standing cost of hoisting.

**Nothing is gated on the pixels.** No raise waits for a hoist and no window is held behind one, so a panel with
no photograph yet shows nothing and takes no clicks — which is also the whole degradation on a machine with no
Screen Recording grant, the cover ladder's answer ending in the same geometry. A window kept out of capture is not
that case: it has its card. **A panel films three times where it once filmed per size**, each waiting for the
capture plane to be idle so none queues ahead of a cover's head batch: a second look `HoistPanels.openingSettle`
after it is built, since an app can put a window up before it has drawn into it; the burial's own film
`burialSettle` after a float goes behind; and a refresh of every picture showing when a cover comes down, paced by
`refreshInterval`, so a buried float follows its content at the rate the desktop is used. Not on a timer — a
screenshot for a window nobody is looking at — and not an `SCStream`, which holds the screen-recording indicator
lit for as long as the window floats.

### Peeks

**A column another display would draw is parked, and drawn on its own display out of its own pixels**
(`Layout.peekingFrames` → `World.peeks` → `State.peekBindings` → `Effect.setPeeks`). macOS draws a window
on the display holding the largest share of it and leaves the rest undrawn (*Layout*), so a column hanging
toward another screen is drawn whole there once most of it is past the edge — over that screen's own
windows, with a hole where it belongs. Nothing emira may call clips a foreign window, so the column cannot
be placed truthfully at all; it is parked, and a peek stands over its own display's share of it.

**The record is the placement pass's**, written with `placedOnScreen` and `parkedSlots` — a peek is in the
second and never the first — and held with them on a display whose cover is not up, so a peek changes in the
batch that teleports that display's reals. `World.isOnScreen` admits one, since the user sees the column,
and `World.window(at:)` finds it on its display's share rather than at its nub. `settlePeeks` emits the
difference, and **holds a dropped peek while the write putting its window on the glass is out**: the
picture is behind every window, so the one arriving hides it, and taken down first it leaves a hole for the
length of the write. A column scrolled away altogether has nothing landing over it, and its peek goes at once.

**It stands where the column would, not over everything** (`PeekPanel`): a borderless, non-activating panel at the back of
the normal level, so a float or a dialog stacks over it as it would over the column, and no tiled window
can, the strip never overlapping. It is cut to its display, because a window of ours at the column's whole
frame is drawn by the same rule: the panel is the slice, and the photograph is laid at the whole frame
inside it.

**The scrim reads a peek as the column** (`PeekPanels.standIn` → `Scrims`): the panel's number is
identified as the window it stands for, at the column's whole frame, so it is veiled as the column would be,
the display's edge cuts the shape square, and a cover's stand-in for that window reads the same answer from
`Scrims.veil(of:)` — which is what makes a transition ending on a peek a non-event.

**The photograph is borrowed, then its own, then frozen** (`PeekPanels`). A column becomes a peek at the end
of the transition that scrolled it there, whose cover filmed it moments before, so a kept still of its size
shows at once; the peek's own film replaces it, and a later cover moving it lends it a newer one. It is
filmed again only when its size changes. None is live, which is a peek's standing cost, and a peek is a
column the user is not working in.

**A click is a click on the column** (`Event.peekClicked`): focus, and the reveal a focus macOS moved gets
(`revealAcrossWorkspaces`), across displays when the peek is on the other one. The focus is emira's to
emit, since nothing moved it.

### Scrims

**An unfocused window is drawn see-through, from the other side** (`State.scrimBindings` →
`Effect.setScrims`). emira cannot set a foreign window's alpha, but it can composite what is *behind* a window
over the top of it, and the window server's own source-over does the blending. Drawn plainly at `v`, that is
the same arithmetic as the window being transparent at `1 − v`; what is drawn is that, frosted and shaded (both
below). `[focus] unfocused-opacity` is the number, `1` and off by default.

**Focus resting on nothing keeps the veil where it was** (`World.lastFocus`). A `nil` focus is routine — an app
focusing a window emira declined, a launcher taking the keyboard, an arrival a moment before it is adopted —
and read literally it makes every window on the strip a candidate at once, the one being worked in included.
The anchor is the shelter an arrival already takes from the same transient (`Engine.arrivalAnchor`), and
appearance is the one reader for which `nil` is a claim about every window rather than about one.

**What it can get wrong is never the blend, only the backdrop.** The shell holds one photograph per display
(`DesktopCapturer`): the display with **every** window taken out of it, leaving wallpaper, icons and widgets.
Hence the one rule — **a window is drawn see-through where what lies behind it is the desktop, or another
window this set is also drawing see-through.** Where an *opaque* window is behind, the photograph would replace
a window plainly in use with wallpaper and the depth of the desktop reads inside out. So the effect belongs to
the strip: `strip` promises windows never overlap, and that promise is what makes one photograph the true
backdrop for every window on the surface. The second clause covers the one overlap tiling does produce — a
column scrolled under a pin, which the strip is laid out beside and never clipped to fit — and it is the
feature's one approximation, since what lies behind a see-through window is the desktop *and* that window's own
content at `1 − v`. The error is `v(1 − v)·(desktop − window)`, spread smoothly across one photograph; declining
instead leaves the front window's own pixels where that blend should be, and a step at the overlap's edge.

**The photograph may be frosted, and the frost belongs to the backdrop rather than to the window.** `[focus]
unfocused-blur` is a Gaussian in points, `0` and off by default, applied to the photograph as it is filmed
(`DesktopCapturer`) — on the capture task, where the render is already off the main thread, and once per film
rather than every time a mask moves. The radius crosses into pixels with the photograph's own scale, and it is
clamped to the display's own extent first, or the blur reads transparency in from past the screen and leaves a
band down every side where the window under it shows unveiled. At `unfocused-opacity = 1` it shows nothing at
all, because there is no backdrop to frost.

**The photograph is shaded, so a veil reads alike over every window** (`shaded`, `veilShade`). A plain mix
adds the desktop's detail at one strength, in encoded values, whatever the window is — and the eye reads the
same step as a luminance ratio of about 8× over a terminal's dark background and under 2× over white, so the
desktop bleeds through a dark window several times louder. So `veilShade` of the veil *darkens* the window by
the desktop's luma instead of mixing the desktop in. The photograph is stored premultiplied as `(1 − s)·D` over
alpha `1 − s·luma(D)`, which the unchanged mask and source-over land as `W·(1 − v + v·s·luma(D)) + v·(1 − s)·D`:
a white window is veiled exactly as a mix veils it, and a darker one shows the desktop in proportion to its
own lightness, pixel by pixel, text included. One alpha per pixel can reach any `A·W + B` whose terms come from
the desktop, and this is the member of that family that scales with the window — so it needs no pixel of the
window at all. The arithmetic is in the photograph's encoded values because those are what the window server
blends. It is baked in at film time beside the frost, and for the frost's reasons.

**The decline is a region, because the rule is one.** An opaque window behind takes its overlap out of the
see-through one's shape rather than disqualifying the whole frame — so a float over the tile you are working in
takes the patch it covers and no more. Standing in for the rest needs a photograph per window, refilmed
whenever anything behind anything redraws. **The occluder and the decline are two subtractions, told apart by
z-order** (`Scrims.veils`, `cuts`): `panes` runs front to back, so a lower index is in front and always comes
out, those pixels not being on the screen at all; behind, only an opaque pane comes out, a see-through one
standing on the photograph as well. The scope follows from the surface: only what this display
**draws** is in the walk at all — a window is drawn on the display holding the largest share of it, so one
hanging past an edge is in one display's walk and takes nothing out of its neighbour's — and a column hanging
off the viewport, its frame running through the parking lot in the corner, forfeits a sliver a pixel wide and
keeps the screen it is on. A peek is walked as the column it stands for (*Peeks*).

**Every shape is a window's silhouette, rounded by that window's measured radius** (`Scrims.veils`) — by id
from a cover's film, or by number from `CornerSurvey`, whichever read it at rest (§5, *The modes*). A
see-through window stops at its corners because outside them is its own shadow, and what is taken out of it
stops at *its* corners because outside those is whatever that window stands on — which keeps the veil beneath.
Subtracted square, an occluder or a decline leaves the window beneath unveiled in a sharp corner, and
subtracted too sharply, a crescent of one: what an app's dialog over its own veiled window shows until it is
measured. Cut too round, it leaves a crescent of itself unveiled instead. Every cut names the windows it
outlined with no reading at rest (`surveyCorners`): a veiled window or one taken out of it, never one no veil
touches. A reading arriving from the survey, or coming to rest there at the radius it had, cuts again.

**A sheet is part of its window, so it is veiled with it** (`Scrims.veils`). A window emira never adopted,
standing wholly on a see-through one, is left out of the mask rather than painted opaque over it, and takes
that window's veil. The photograph standing in for the window behind the sheet is the one standing in for it
everywhere else, so the whole window reads as see-through, sheet included — and it is how the cover already
draws it, because a window's still carries its child windows. *Wholly* is what keeps a popup hanging off the
edge of a window opaque, rather than veiled only where it overlaps. **The frontmost window on the glass is
never a sheet**: a window is veiled because focus has left it, so its sheet stands behind whatever focus went
to, and a stranger in front of everything is a window just opened that no scan has named yet — which, taken for
a sheet, would open under the veil it landed on.

**Which layout a window is on is the core's fact; how the desktop stacks is the shell's**, which is the seam
`capture` already sits on. So a `stack` workspace declines in the core — `State.scrimBindings` never names its
windows (`veiling`), and a cascade therefore costs no window-server read and no path boolean — while the
physical stacking, which includes the windows emira never placed, declines in the shell, off one
`CGWindowListCopyWindowInfo` in z-order per rebuild, the only public list that carries one. A pin is on no
layout, so it keeps its veil beside a cascade.

**Which windows to take out is read just before the shot, so it is read again just after.** A window ordered
in between the two was not excluded and is in the photograph — behind every veil until the next film, which no
focus change brings. So a film whose second reading shows a window at layer ≥ 0 the first did not name is taken
again against the newer list (`DesktopCapturer`, three attempts), and otherwise given up, leaving the
photograph already held.

**The photograph is refilmed only when the desktop is quiet** — on the first set that names a display, on a
display change, and after a cover comes down, throttled by `Scrims.desktopMaxAge`. Never on a focus change:
the window server serializes screenshots, and a focus change is also a cover, whose batch is the one latency
anybody can feel. A desktop widget therefore ticks late behind a window you are looking through. A new
`unfocused-blur` is the one refilm the throttle does not pace, because a radius change does not leave the
standing photograph stale — it leaves it wrong. A film that *failed* is still an attempt and still paces the
next one, or a desktop that declines to be filmed at all is asked again at every cover and every set. A film
that never *asked* for the photograph is not one (`veiledAsked`): a boot with something parked sends the tarp
ahead of the first set, and its film of the lot's strip alone would otherwise pace the veils off the glass.

**Nothing is filmed or cut while a full-screen window's Space is in front** (`Effect.setDesktopShown`). A
display showing one has no desktop on it: its film is black, and its reading lists none of the desktop's
windows, so a cut takes every veil off. The two edges come from different witnesses, each the one that is right
about its edge. Going, the core says so (`State.desktopsUnderFullScreen`): a window going full screen keeps the
keyboard, the window in front of a display is the one last focused there, and the core knows it before macOS
has begun taking the desktop away. The window server's readings change only once the film has gone black.
Coming back, the core is early: macOS holds every change to a desktop window until its Space switch is done,
and for a few frames after, the reading still has the window that was full screen at that size, over its
neighbours. So the plane holds until its own scrim is on the active Space and the reading has stood still. In
between it holds its photograph and the mask as it last stood still (`Scrims.steady`, since the window going
full screen grows over its neighbours a few milliseconds before the core says why), turns away a film in flight,
and owes one, taken as the desktop comes back whatever the throttle says.

**No display nobody is veiling is ever filmed** (`Scrims.wantsPhotograph`), which is the whole of what the
setting being off costs: no capture at boot, none every `desktopMaxAge` after, and no photograph held. The
core names no window while `unfocused-opacity` is `1`, so the shell reads the set it is given rather than the
config, and the cover reads the same answer by asking for the backdrop and getting `nil` — a stand-in under an
opaque desktop is built with no veil layer to carry at zero and place every frame. It is **sticky** once
taken: an empty set is also what a drag looks like, and a hand putting a window down has to find the backdrop
standing rather than wait out a capture, so a session that turns the setting off keeps its last photograph —
never refreshed — until the daemon restarts. A display holding a tarp is filmed for the tarp's strip alone and
keeps no veiled photograph, so this stays true of it (*Tarp*).

**A set describes a desktop, so it does not arrive ahead of one** (`Engine.settleScrims`). The veil is
appearance, and the rule for when appearance may change is the rule for when a window may move: a display
whose cover is not on the glass keeps the set it is drawing and takes the new one in the batch that teleports
the reals — the same hold `writeTruthPlane` makes over that display's share of `placedOnScreen`. Held, the set
is painted under the cover and the stand-ins over it follow it there, so the veil travels with the geometry it
belongs to. Emitted at the command it would land in the capture head instead, where the veil steps over a
desktop that has not begun to move. It is also what makes `Reconstruction.veil`'s "as it was filmed" true: the
plane still holds the old answer at the moment a layer is built.

**A display with no cover over it holds its set for its writes instead** (`World.inFlight`). A set is masked
against the window server, and the batch that writes the frames reaches the plane before any of them has
landed, so a set sent with it is cut around where the windows were. So an uncovered display keeps the set it
is drawing while a write that touches it — where the window stood, or where it was sent — is in flight, and
takes the new one with the last `axLanded` or `axFailed`: one set, masked once, against a desktop that has
stopped. A hand resize, a float toggle and every move under `off` take this path. A covered display is not
held for its writes, because until its cover comes down the stand-ins draw the veil, from the core's geometry.
A focus change on a held display waits with it: against a hung app, as long as a write takes to give up, which is
about a second for each of that app's windows the group moves.

**Every frame in the mask is the window server's, and the core says when to read it.** A binding names a
window and its veil, and carries no rectangle: the stacking is read in one
`CGWindowListCopyWindowInfo` as a set arrives, emira's own windows with everything else, so a mask is one
reading of the desktop rather than the core's targets beside the window server's positions. A frame carried in
the binding would also turn every echo of our own write into a new set, since an app lands a fractional target
on whole points. What a set without geometry cannot say is that the desktop moved under it unchanged, so **the
core sends the same set again when the desktop settles**: when every write touching a display has landed, and
when a window emira will not write back — a float, or a frame its app already refused — stops where it put
itself (`windowSelfPlaced`). A tiled window that stopped anywhere else is written back, and recut when that
lands. **A window off the layout reaching or leaving the glass is a recut too** (`Engine.restacked`): it moves
no veil, so no set changes for it, but a mask was cut around a float that has since closed, minimized or
stopped being drawn, and one that has just been adopted needs cutting out. A closing window is already let go
of when its `windowDestroyed` is reduced, so that recut closes the hole at once, over its fade. A covered
transition's landings come no later than its `endTransition`, and the set goes ahead of the dismissal in their
batch, so the repaint lands while the cover still hides the scrim. A repaint that changes nothing stops at the
shape it would rewrite (`ScrimWindow.setVeils`), which is most re-sends.

**No moment the core can name is late enough, so the plane watches the window server** (`Scrims.watch`). A
window's move reaches the server *after* the AX write that caused it has landed and after the app has
reported its new frame — 8 to 42 ms later, measured on one display with two windows — and nothing announces
it when it arrives. So every event the core has is early, and a mask cut on one of them is cut around where
the windows were. A set is painted at once and then cut again each time the reading changes, ending on quiet
(`settleQuiet` readings with nothing new) or on a deadline (`settleLimit`). It is `HoistPanels`' fence in
another place: what the window server is showing can only be found out by asking it. What makes this
affordable is the layer tree — a re-cut moves the shapes and names the veils they already carry, which
leaves a veil fading through it undisturbed (`ScrimWindow.set`), and a reading that changes nothing paints
nothing at all.

**A write still out holds the watch open** (`Scrims.isWriting`, from `FrameWrites`). Quiet is evidence about the
server and says nothing of an app that has not got to the write: it moves when it recovers, with the set held for
that landing and the move's echo dropped as the write's own, so nothing else would read it. So a watch reads on past
`settleQuiet` and `settleLimit` for as long as any write is out, and one starts as a group goes out
(`FrameWrites.onBegin`) if none is running. Quiet still ends what it can answer: a stale frame is dropped on its
own schedule. Past its settle a watch is waiting on an app, for up to a second, so it yields to the frame loop
(`Scrims.isPainting`).

**Under a cover the watch waits** (`ScrimPlane.setCovered`, from the raise until the dismissal begins). Every
reading synchronizes the cover's own commit, one a frame, so a watch running under a spring costs frames, and
the scrim it would correct is out of sight. A set there is cut once, because the cover's stand-ins draw the
veils that cut decides (`veil(of:)`), and a watch already running is disowned. The dismissal starts one watch
for a display that holds a set — not the end of the fade, since the fade is what reveals the scrim.

**A pane management has let go of is out of the walk entirely** (`Scrims.departed`, from
`WindowRegistry.departedNumbers` — the set a cover's base already cuts a hole for). A window closes on the
glass long after AX says it is gone, the length of its app's teardown, and nothing announces the moment it
leaves. Skipped rather than subtracted, because a decline is a claim about what lies *behind* a window and a
window on its way off will not be behind it a moment later: the mask that ignores it is the one that stays
right, and none is owed a re-cut when it finally goes. What it costs is a veil painted over a window still
showing its last frames, against a hole that outlives it by the length of a quit.

**The stacking also moves with nothing in the core to say so**, which the settle watch above does not reach: a
window emira never managed arrives on the glass or leaves it, and no set is coming to recut the hole the mask
was cut around. So the reconciliation sweep — which reads the whole window list every interval anyway, past
its own paint gate — fans out the one fact it can see for free, that the on-screen set is not the one it saw
last (`WorldWatcher.onStackChanged` → `Scrims.recut`). A re-cut that comes out the same paints nothing, so a
quiet desktop costs a set comparison. One that changes the mask is watched until the reading stands still, as a
set's is, so the mask held while a desktop is out of sight (`Scrims.steady`) is never one a re-cut has since put
right. A foreign window that *moves* is still corrected only by the next set.

**A managed window can leave a mask with no set on the way too** (`WorldWatcher.onWindowMoved` →
`Scrims.expectMovement`): an app placing itself, or a write given up on landing after all. The core has nothing to
recut on. A tiled window that stopped elsewhere is written back and recut when that lands, which from a hung app
is a second off, and one that stopped where the strip wants it writes nothing and looks exactly like the echo of
our own write stopping, which is most `windowSelfPlaced`s and is not worth a window-list read under a cover. So the
shell reports every move no write is answering for, ahead of reading its frame, since an app can stop answering
the moment it has moved, and the plane watches until the reading stands still. A report mid-watch starts its quiet
over rather than restarting it: reports outrun readings, and a watch restarted for each would never take one.

**An announced window is watched onto the glass** (`WorldWatcher.onWindowAnnounced` → `Scrims.expectArrival`).
An app announces a window — an unknown main window, then `AXWindowCreated` — 13 to 34 ms before the window
server lists it, measured on an AppKit window, and the scan that names it lands 150 to 190 ms after that. A
window opened over a see-through one would stand under the veil until that scan, or its arrival's cover. The
announcement arms a watch of the settle watch's shape across every veiling display: each reading at
`arrivalInterval` cuts every mask, quiet counts only once the stacking has moved — before that the window is
still on its way — and the watch ends `arrivalQuiet` readings after the last change, which outlasts the open
animation's hold at its overshoot, or after `arrivalLimit` readings regardless. It yields to the frame loop as
reconciliation does (`Scrims.isPainting`): a reading mid-transition is skipped rather than waited on, and the
set at that transition's teleport cuts the mask anyway. The newcomer is a stranger in front of everything, so
it comes out of the veil at the first reading that has it.

**A pane the reading has not caught up with declines nothing** (`Effect.setScrims`'s `moving`,
`Scrims.staleFrames`). Painting at once and correcting is enough wherever a cover hides the first cut, and a
a pin is where it does not: the cover is cut around it so it stays live (`settleCoverClearing`), so
the pin is the one window on the glass carrying the server's lag in the open. A column that focus has just
left goes opaque in the very set that teleports it, and a decline against where the server still has it cuts
the pin's veil to a sliver for as long as the lag lasts. So the core names what it has written — a write in
flight, and everything a cover still holds stand-ins for — and the plane records each at the frame it was
still being read at; a pane standing there is one that has already gone, and takes nothing out of anything.
The record is dropped the moment the reading moves, which is the only evidence the server has caught up, and
the watch's own end is the backstop for a write it will never show.

**A set is one display's**, as its photograph and its surface are, and `Effect.setScrims` names which. A
display holding its veil is then simply one that was sent nothing, and its neighbour's focus change cannot
repaint it against a stacking its own writes are still moving through. It is also what lets one batch dissolve
on one screen and cut on another, which is what those two words mean per display.

**A window in the hand lifts every veil** (`State.scrimBindings`). A mask is cut once per set, and a hand moves
a window between sets: a dragged float leaves its hole where it was picked up, and a shrunk one leaves a hole
larger than itself. So the set is empty from the frame report that latches `Drag.subject` until `dragEnded`.
The veil comes off **at once** as the window starts to move — the set is a `cut`, and an empty one takes the
mask and the window's alpha away in one turn, rasterizing nothing and reading no window list, because a fade
would be a fade from the wrong holes. It
comes back as an ordinary set once the window has stopped and whatever `dragEnded` re-tiled has landed, cut
against where they came to rest, and dissolves in from an empty mask exactly as a focus change dissolves.
`dragEnded` rather than the mouse-up is what makes that true: an app is still draining a resize when the
button comes up (`WorldWatcher.beginSettle`). Tracking the window instead would be a window list and a
display-sized mask per frame report, and the hole would still trail the window by an AX round trip across
everything it passes over. A press that moves nothing lifts nothing.

**A repaint is a cut or a dissolve, and the core says which** (`ScrimChange`). `ScrimWindow.cut` is a layer
of ours rather than a view's, so no delegate suppresses Core Animation's implicit animation and every repaint
alike would dissolve over a quarter second — a correction included, which the eye reads as the window deciding
to become transparent by itself. Actions are off, and the dissolve is asked for by name. **A veil that moved is
a `dissolve` and fades over `ScrimWindow.fadeDuration`; everything else is a `cut`** — a hand's lift, and a set
the desktop merely settled under. That is what gives a focus change between two columns already on the glass —
which scrolls nothing, raises no cover, and so has nothing else drawing it — the fade the covered case gets
from `Reconstruction.refreshVeils`. It is the core's word and not the plane's guess because the core is what
knows *why* a set changed: an empty set looks the same whether a hand emptied it or focus landed on the last
veiled window, and a mask moving under unchanged veils looks the same whether the desktop settled or the user
did something. The plane keeps no memory of what it last drew.

**The mask is a layer tree, and a veil is a layer's opacity** (`ScrimWindow.setVeils`). One `CAShapeLayer`
per see-through window, its path the shape above and its opacity the veil — so where a window *is* and how
see-through it is change independently: a path is written with actions off, and a veil is an opacity animation
the render server runs. That is what lets a correction land mid-fade without ending it, which one rasterized
image cannot do, since every repaint of it replaces the whole mask. Measured on the development display
(3420×2214), the shapes cost 0.24 ms against 2.1 ms for the image, and a fade was checked against a sibling's
path, its own path, a layer arriving, a layer leaving and a retarget: it survives all five, and the retarget
starts from where the fade has got to rather than from where the last one was going.

**The window's alpha is only a gate**, flipped at once when there is a photograph and something see-through,
and back when the last veil has finished going (`CATransaction`'s completion). Fading the window's alpha
instead looks like a different animation beside a veil moving: AppKit steps a window's alpha on the main
thread at 60 Hz along a front-loaded curve (41% in the first frame, 83% by the third), and a busy main thread
delays the whole of it, where a layer's opacity is drawn by the render server at the display's rate.

**The cover carries the same veil, drawn through the same photograph** (`Reconstruction.veil` and
`Reconstruction.backdrop`, read from `Scrims.veil(of:)` and `Scrims.backdrop(of:)` when a layer is built). A
cover is a photograph of the desktop it replaces, so stand-ins that drew every window opaque would flash every
unfocused window solid for the length of every covered transition. A stand-in is drawn opaque with the scrim's
own photograph laid over it at the window's veil, cropped by `contentsRect` to wherever the stand-in stands on
this frame — so the desktop behind stays put while the window travels, and both planes land one blend, frost
and shade included. With no photograph there is no veil layer, and the stand-in is as opaque as a scrim with
nothing to draw leaves its window. It is read at build time
for `LayerBinding.isFocused`'s reason — a stand-in stands for the window as it was filmed, which is what keeps
the raise pixel-identical — and asked again by `Reconstruction.refreshVeils` whenever the plane's answer moves
under a cover that is already up. Asking the scrim plane rather than deciding again is what keeps the two
planes to one decision.

**A veil moves with the motion, not after it** (`CompositingExecutor` calls `refreshVeils` at the end of every
scrim run). A transition's own set arrives at the teleport, so the stand-ins fade to it over
`Reconstruction.veilDuration` while they are still travelling — a layer opacity on the GPU, costing nothing a
blit does not already cost. Left to the cross-fade instead, the whole change would land after the strip had
come to rest, which is correct and reads as two events: the transition, and then the desktop catching up.

**What the cover does not carry is the decline.** A stand-in is veiled over its whole window and its
photograph holds no windows, so wherever a stand-in stands over something other than the desktop — a dialog
emira floats by role, left behind a scrolling column — the cover shows frosted wallpaper where that window is.
Carrying the decline would take a mask per stand-in, rewritten every frame wherever the overlap slides —
where the cut around a pin is one path, rewritten twice a transition. It lasts only as long as the motion, and there
is less of it to carry than the rule once implied: a see-through window behind another is no decline at all,
so the two planes part company only over the opaque ones. A cascade raises no veil to disagree about, and a
pin — cut out of the cover — and a hoisted float are never under a stand-in.

### Tarp

**A parked window is drawn over by a patch of the desktop with nothing parked in it** (`State.tarp` →
`Effect.setTarp` → `Scrims.setTarp`, `TarpWindow`). We cannot hide the nub parking leaves (`PRINCIPLES` §5), so
the presentation plane paints over it: the desktop photograph, with the shadow of every window that is *not*
parked drawn back in exactly as a stand-in draws its own (`WindowShadow`), and each of those windows cut out so
its own pixels stay live. Against the real corner beside a tiled column it is within 3 levels in every channel,
for the key shadow and the other alike.

**Which windows are parked, and where, is the placement pass's record; where each stands is the window
server's.** `writeTruthPlane` records the slot it parks every window in (`World.parkedSlots`), as it records
`placedOnScreen`, and the tarp carries those slots, the lot and the focused window. The shell draws over a
window only while the window server shows it standing in its slot (`TarpCut.cut`, within `Tolerance.identity`)
— so a park still landing, or one an app refused, stays in view rather than being painted over wherever it is.

**The patch reaches as far as the nubs' shadows do.** Every nub's on-screen part is padded by the unfocused
shadow's reach — or the key shadow's where the key window may be parked: the one the core names, or any of
them when it names none, since a workspace with nothing on it leaves macOS's key window where it was. It is
whole points, because a window frame is, and the photograph has to sit on the pixels it was filmed from. The
edges inside the display fade over `TarpWindow.feather`, so a shadow's tail past the padding meets the desktop
without a step; the display's own edges do not, since the nubs stand against them.

**A neighbour's hole reaches `TarpWindow.rim` past its frame.** macOS draws a window's dark rim just outside
the frame, and the hole is what leaves it live; cut at the frame, the rim is lost at the corners. A neighbour's
shadow is cast from its silhouette near the patch alone, since its far edges are past their reach.

**The strip a tarp covers is filmed untouched** (`DesktopFilm.strip`): the scrims' photograph is frosted and
shaded for its blend, and a tarp has to show the desktop as it is. One film serves both. The strip runs from
`TarpWindow.band` inside the lot's edge to the display's, the whole height of it, and is copied out of the
capture rather than cropped, which would keep the whole display's buffer alive behind it.

**It is cut with the veils, from the same reading, and sent on the same terms** — `Engine.settleScrims`' gate
in the core, and the settle watch, the arrival watch and the stack-change recut in the shell. It is cut
**first**, because what it is drawing over is out of the veils' walk as a departing window is: a parked window
is not meant to be on the glass at all, and declining a veil over one leaves a column peeking past it unveiled
where the nub stands behind. And it is **cut again the moment a cover starts to come down**
(`ScrimPlane.setCovered`): the one cut it gets under a cover is taken while the parks are still landing, and
the fade would otherwise open on a nub.

**A cover's base leaves out what the tarp is drawing over** (`BaseRequest.concealed`), so a transition shows
the corner the desktop around it does. Filmed at 60 fps through nine workspace switches, no frame shows a nub.

**`TarpWindow` holds `alpha 0.999`**: at full alpha the parked windows under it report themselves occluded,
and an occluded window is one its app may stop drawing — the flash on revealing it that a nub exists to
prevent. It stays above the cover's `254/255` because its alpha is a gate, never a fade: what the window
server leaves uncomposited beneath it is never shown through it. It takes no clicks, so a nub is still a grab
handle under it, and it goes with the daemon, which is when a hand needs one.

**A focus change moves the key shadow, and the tarp moves with it.** macOS switches a window's shadow in one
step, and the tarp's set follows the same focus report, so the two land within a frame of each other.
**While a window is in the hand the tarp is lifted**, for the veils' reason: it is cut once per set, and a
window carried across the corner would pass under a patch cut around where it was picked up.

---

## 7. The shell, subsystem by subsystem

`EmiraShell` is where every framework lives. It stays thin on purpose: policy that can be pure, is.

| Area                      | Owns                                                                                                     | Its seam (what a test substitutes)                  |
| ------------------------- | -------------------------------------------------------------------------------------------------------- | --------------------------------------------------- |
| `Runtime.swift`           | the pump; the only writer of `State`                                                                     | `Executor`, `FrameClock`, `HoldTimer`               |
| `Executor.swift`          | `EventSink` + the `Executor` protocol                                                                    | `MockExecutor` records effects                      |
| `AX/`                     | the truth plane, in three directions: read (`AXEnumerator`), write (`AXExecutor`), watch (`AXObservers`) | `WindowSource`, `WindowWriter`, `ObservationSource` |
| `WindowRegistry.swift`    | window identity: mints `WindowId`, binds AX ↔ `CGWindowID`                                               | — (pure joins live in `WindowIdentity`)             |
| `WorldWatcher.swift`      | the live world's _policy_: boot scan → adopt → watch → reconcile                                         | driven entirely through the three AX seams          |
| `Capture/`                | SCK stills, the batch deadline, the one `WindowId`-keyed photograph store (`SurfaceCache`)               | `SurfaceCapturer`, `CaptureStore`                   |
| `Compositor/`             | an overlay + reconstruction per display, the plane over them, the Y-flip, effect routing                 | `CoverSurface` / `CoverPlane`                        |
| `Guide/`                  | one guide window per display: `GuideSubject` reads the truth plane into a `GuideInput`, `Guide` decides what is up and arms a dwell per guide, `GuidePanel` owns the window; the drawing is `EmiraGuide` | `GuideSurface`; `GuideInput` is pure |
| `Pointer/`                | hide/show, warp, and the two sample readers                                                              | `CursorSurface`                                     |
| `Display/`                | `CADisplayLink` → `tick(dt)`, a hold deadline per cover, and the display set as a source                 | `FrameClock`, `HoldTimer`                           |
| `Input/`                  | the two intent sources: chords → `Event.command` through Carbon `RegisterEventHotKey`, or a consuming `CGEventTap` for the fn ones; and a gesture `CGEventTap` → the three trackpad events | `HotkeyBinder`, `GestureTapper`   |
| `Config/`                 | the half that needs a disk: read → watch → report                                                        | `FileWatcher`                                       |
| `Ipc/`                    | unix socket, JSON-lines, `Request` → `Reply`; `watch`'s two streams (`DesktopSubject`, `DesktopPublisher`, `PresentationPublisher`) | a real socket, in-test; `Watchers` |
| `MenuBar/`, `Onboarding/` | the two GUIs; the policy half of each is pure                                                            | `StatusModel`, `OnboardingModel`                    |
| `Teardown.swift`          | the exit path: place the quit cascade, wait, bounded                                                     | `WindowWriter`                                      |

A few facts that a change is likely to trip over:

**AX hygiene is not optional, and most "slow AX" pain is self-inflicted.** Eight rules, each of which a change
can quietly break:

- **Touch as little of the tree as possible.** Chromium/Electron and JVM apps spin up a _heavyweight_
  accessibility engine the moment a client touches their tree, which slows the whole app. Fetch window-level
  elements only, cache `AXUIElementRef`s, never descend below a window, and don't re-query what an observer
  already reports. Naming the *application* element's own children is not a descent — it answers windows and a
  menu bar — and it is the one place the rule bends, for `kAXWindowsAttribute` going empty below.
- **The `kAXEnhancedUserInterface` bug.** With it on (Chromium/Electron enable it), `setFrame` gets animated and
  positions come out offset. Toggle it off immediately before a set and restore after — read before written,
  never introduced to an app that didn't have it, never left off.
- **Never block our own run loop.** AX setters are synchronous Mach IPC. They run off the main thread on serial
  per-app lanes under a short `AXUIElementSetMessagingTimeout`, which protects _us_ and does nothing for the app.
  The window server is the one round trip this rule cannot answer: `CGWindowListCopyWindowInfo` waits on our own
  pending Core Animation commit, so no thread makes it cheap and the caller yields instead (§ reconciliation).
- **Expect clamping.** Apps clamp to their own min/max, so landing exactly can take size → position → size. What
  an app answered is then a fact the geometry consults (`World.corrections`, §6) rather than something re-asked.
- **An app clamps to the display it last knew.** A write onto another display is clamped against the one the
  window left until the app notices the move, a run-loop turn or more later (~20 ms for an AppKit window), and
  re-asserting at once is clamped the same way. So a tiled write that crosses displays waits that out before
  its corrective pass (`AXWindow.place(at:crossing:)`, judged in `AXExecutor` from the registry's last frame);
  a park does not, since what it lands at describes the slot.
- **Write whole points.** AX stores integers — a position floors, a size rounds half down — so the truth plane
  rounds every frame it writes (`Layout.targetFrames`, the pins) and a landing is exact or is the app's answer.
  The reducer's diff and the executor's landing report read one threshold, `Tolerance.placement`; a window
  landing between two thresholds is re-written with the identical frame on every pass.
- **An empty `AXWindows` is not proof of an app with no windows.** Finder stops answering it — `.success`, empty
  array — while those same window elements are still the application element's children, and an app contributing
  nothing simply leaves `World`. An answer that is *empty* is asked again as `AXChildren`; an answer that
  *failed* is not, since that is usually the messaging timeout and a second one would double what a hung app
  costs its lane.
- **The window classifier is failable, in three directions.** `kAXWindowsAttribute` is not a list of windows —
  Finder answers it with the desktop, and the fallback above adds a menu bar. An unrecognized **role** means
  "not a window", which is what filters both. The other two are app chrome that happens to be an `NSWindow`,
  each a conjunction because either half alone has real windows behind it, and both are dropped at the AX
  boundary:
  - **No title bar and not resizable**, whatever the subrole says — except `AXUnknown`. Zoom's toolbar popups
    answer `AXStandardWindow`, can be main and take focus; only their shape gives them away. A decorationless
    terminal has no title bar but resizes, and a settings window is fixed-size but titled. "Title bar" is any
    stoplight button *or* `AXTitleUIElement`: a unified toolbar hides the title, and a titled window with
    none of closable, miniaturizable or resizable lists no buttons.
  - The literal subrole `AXUnknown` **and** an `AXMain` that is not *settable* — Chrome's Cmd-F find bar, a
    full entry in the list, frame and title and all; a JVM's Find Action popup. An unrecognized subrole that
    can still be main means "a real window we leave alone", **whatever its shape**: a JVM draws its dialogs
    undecorated and fixed-size (IntelliJ's Confirm Exit, Trust Project), so the shape test would decline every
    one of them, and an unmanaged dialog is one nothing brings back once it is buried.

  Sheets and popovers are classified by role before either test, and a full-screen window by `AXFullScreen`,
  so neither is ever judged by its shape. **An `AXDialog` with a full-screen button is a main window a modal
  is blocking** — AppKit derives the subrole from `canBecomeMain`, which a modal turns off — and tiles: a
  dialog never has that button (a titled `NSPanel` and an `NSAlert` both lack it), and a window that can be a
  full-screen Space's main window is a document window by definition.
- **AppKit derives a window's subrole from `canBecomeMain`.** Two windows with identical style masks report
  `AXStandardWindow` or `AXDialog` purely according to whether the app overrode that method, so a decorationless
  terminal — which must override it to be typable at all — is indistinguishable from a decorated one by subrole,
  and the stoplight buttons alone are worthless as a signal. It also means subrole and settable-`AXMain` are one
  fact read twice on the AppKit path; the conjunction earns its keep off that path, where a toolkit growing its
  own AX tree can answer `AXUnknown` for an ordinary window and the settable `AXMain` is the half to believe.
- **Adopting a non-window is not free even though it never tiles.** It mints a `WindowId` per appearance (a find
  bar is opened and closed all day), attaches an observer, and enters `World.window(at:)` — which prefers floats
  over tiled windows, so it wins the `follows-mouse` hit test over the page underneath it and takes focus it
  cannot hold.

**AX identity is the fragile part.** A match must be **unique in both directions** within `Tolerance.identity`
(2 pt) or it is not a match — a nearest-position match always answers, and a wrong answer is permanent and
invisible. Two joins run on the same scan against the same two lists: `WindowIdentity.bind` (which
window-list entry is this AX window) and `WindowIdentity.succeed` (which arriving window is standing where a
departed one stood). Both are pure.

**`bind` weighs owner, then frame, then the window's own number.** Frame can fail two ways. An app can keep
a second entry on a window's own rectangle — Rex glues a cursor-effect panel over every terminal, on screen
and untitled, and Safari keeps an off-screen twin of a full-screen window — and frame cannot say which entry
is the window. Or a frame read stale lands on another window's entry, alone on that rectangle. The number,
where the Accessibility API names it (`WindowNumber`, `PRINCIPLES.md` §2's second exception), is the answer
to both, and it only narrows: it keeps the candidate carrying it, and a number none of them carries puts the
window's entry somewhere else, which is a rejection the next scan retries, never a match on the number alone.
It is a round trip into the app like any attribute, so an app that times out on it has not answered, and the
scan says so. Without that answer — the symbol gone, the element no window — the window server's on-screen
flag breaks a tie where it can, and otherwise the window is unmanaged rather than guessed at.

**The list is read at every level an app's own windows stand at** (`WindowListEntry.windowLevels`) — normal,
floating, and the modal-panel level an open/save panel is presented on. Above them is chrome nothing binds to,
and the width is the safe direction anyway: uniqueness means an extra candidate turns a match into a visible
rejection, never a wrong answer. A window AX lists and the read cannot see is the expensive case, because it
makes "every on-screen window is managed" unsatisfiable and the heartbeat below asks forever — and asking is a
`kAXWindowsAttribute` read into the app, which some toolkits answer by taking key back off a panel the user is
typing in.

**`WindowRegistry.rebind` is the only thing that re-points a binding**, and it buys native tab groups: keeping
the `WindowId` makes a tab switch _unobservable to the core_, so the column, its width, its workspace and its
float state survive one without a single `Event`. Three maps move together or the seam leaks — number, element,
and the record's element. A destroy notification therefore **waits for one scan** before retiring an id. What
it may *not* carry across is a picture: every photograph held by id — the cover's kept still, a hoist's, a
peek's — is of the window the id named before, so a re-point to another number drops them
(`WindowRegistry.onRebound`), keeping only the corner reading, which is the chrome's.

**The group's rectangle is the only evidence, and the tab AppKit selects is given it** — not a background
tab's own frame, which is wherever that tab was last shown, since a write reaches only the selected one. The
first time a tab is ever shown, AppKit also fits it onto the screen, so a never-selected tab picked in a group
hanging off an edge — a peeking or a parked column — lands on the group's rectangle **slid** onto the display
(`WindowIdentity.slid`, against each display's frame and visible frame from `WindowSource.screenAreas`). Same
size, one place, so the join is still on the frame and nothing looser.

**Whether emira may change which app is active is macOS's decision, and `activate()` returning `false` is the
only sign it went the other way.** A background agent is not always eligible, and one launched from a terminal
can find itself able to bring _that terminal_ forward and nothing else — which reads as one app refusing focus
forever rather than as a refusal at all. `AXWindowWriter.focus` answers a refusal by writing `AXFrontmost` on
the application element: the Accessibility API, which emira holds a grant for, rather than AppKit activation,
which is the thing being withheld. It goes out **only** on a refusal, so the common path keeps its latency and
the cross-app ordering `FocusIntent`'s ticket buys. A focus neither route lands reports nothing, so no
`appActivated` is claimed for an activation that never happened.

**The keyboard rests on nothing in a window of a second process** (`FocusSink`). Taking focus off a window
means handing it to another, so the sink is one: a point of a window, transparent, below the normal level —
which also keeps it outside `WindowRegistry.windowLevels`, and so out of the desktop emira reads — that
swallows every key. It is this executable run again with `--focus-sink`, because bringing a process forward
raises every window that process owns, and the daemon's peeks sit at the back of the normal level, where being
raised would put them over other apps' windows; a process of its own also takes keys while the daemon's main
thread waits on AX. `AXWindowWriter.focusNothing` tells it which display to stand on, with a line on its stdin,
and brings it forward by writing `AXFrontmost` on its pid — straight to the route `focus` falls back to, since
AppKit activation is what macOS withholds from a background process. It starts with the daemon, because a
process takes the keyboard only once it has checked in with the window server; it orders its window in only
once brought forward, since a window put up at launch is taken as the launch asking for the front; and its
stdin closing is the daemon going away. Its activation reaches `WorldWatcher` as any app's does, which is what
stops a parked app's own reports passing for keyboard focus while the sink holds it.

**A focus report that went out as a read is judged against the request order it left under, not the window
it names.** `NSWorkspace` names an activated app and not its window, so the window is a read on that app's
lane (`ObservationSource.focusedWindow(of:)`), and the liveness probe a displacing report costs is another. A
lane can hold either behind a placement batch for longer than the next keypress takes, and an answer landing
after a focus command describes the desktop the command changed — which the core would read as the user
asking to go back, and re-aim the scroll at where it started. So `WorldWatcher` takes `FocusIntent.newest` as
each read leaves and drops an answer `isCurrent` no longer holds for. The marker is request *order* and has
no clock — a lane that is merely slow is not a reason to doubt its answer — where the record `FocusIntent`
keeps for the app's own notifications is bounded by its grace, and that is the half the grace still covers.

**What the record swallows is asked again as it clears** (`FocusIntent.onCleared` → `WorldWatcher.settleFocus`).
While it stands, a real report naming a window on it is indistinguishable from our own echo — the pin fence puts
the pin there, and every request re-arms the grace, so a burst of closes holds it for as long as the burst — and a
click on that window is dropped with nothing coming to repeat it. So the moment the record clears, the active
app is asked once which window has focus, and the answer is passed on as it stands: nothing is left to mistake
it for, and a desktop that has gone quiet is not an app mid-guess, so none of the filters above applies. The
same read covers an activation of ours that macOS refused, which otherwise leaves the core on a window whose
app never came forward. A read overtaken by a new request is dropped, since that request's own clearing asks
again.

**Except an answer naming the focus the core last wrote**, which is no news: the desktop agrees with the core's
own request, and whatever the core has done since is its own decision. A record whose newest request was for
**nothing** is not asked again at all: what the desktop names then is the window the sink took the keyboard
from, and hearing that as `.system` would undo the verb that asked for nothing. The request also makes every
window asked for before it stale, so a focus still out on its lane neither activates nor reveals on its echo.
So the record keeps which of its requests were focus (`FocusIntent.Purpose`):
the pin fence's activation goes on it through `WindowWriter.bringForward` as `.stacking`, since the core never
holds the pin it raises, and a pin that keeps the keyboard is still passed on.

**An app's own focus report is keyboard focus only while that app is the active one.** A close lands when its
app gets round to it, so an app the user has already clicked away from still picks its next key window and
still posts `AXFocusedWindowChanged` for it — which, believed, puts the core on a window of an app nobody
activated, with nothing ever coming to correct it. So `WorldWatcher` admits the notification only from the
app `NSWorkspace` last activated; a move to another app arrives as that app's activation, which is a read of
its own. The same fact bounds the question that tells a backfill from the user (`PRINCIPLES.md` §4): **only the app that lost
the window fills its hole**, so a report from another app is focus leaving and is never asked about a window
mid-close. A quit is where macOS does choose the next app, and it keeps the question, because `appDeparting`
forgets the quitting app before there is anything to compare it with. **Silence is neither answer**, so
`WorldWatcher.confirmAlive` asks until the app says: read as dead it leaves the core on the old window and the
keyboard's veiled, read as alive it moves focus off a window that may be closing. The answer is about one report,
so a newer report drops it.

**Focus in a sheet is focus in the window it is attached to.** A sheet is never in `AXWindows`, so the element
`AXFocusedWindowChanged` names is one the registry does not know — and AppKit posts no focus change when the
sheet goes away, so focus left on anything but its window never comes back to it. A notification naming an
unknown element is therefore a question rather than an answer (`WorldObservation.focusMovedUnmanaged`), and it
becomes the same read an activation costs, which names a focused element's `AXParent` when that is the window
the registry knows. **A read that times out is asked until the app answers** (`WorldWatcher.maxUnansweredAttempts`
in a row, then `reconcile`): an app putting up a sheet stops answering AX for longer than one `AXClient` timeout
while the sheet comes in. The parent is part of the read: a focused element the registry does not know, whose app
did not say what it hangs from, is no answer yet. **An unanswered read is nothing at all, never `nil`.** The element
such a report names is as likely a window arriving that nothing has bound yet as one emira will never manage, and
only the app tells them apart — where a `nil` read into a timeout puts the core on no window, with nothing standing
to correct it. An answer is current however late it comes, so the only thing that overtakes one is its app losing
the keyboard. **An answer naming no window is a different fact** (`FocusedWindowRead.unreadable`): an app with nothing
focused, asked once more (`maxFocusReadAttempts`) and left to stand, since polling it would run on every activation
of an app with no windows open.
**A report on an element nothing has bound yet is answered when it binds**: a window that takes focus as it
opens is reported before the scan binds it, and reads as focus on nothing emira manages, with no report after
it. A tiled arrival hides that, the core focusing it on adoption; a floated one — a rule's, a dialog's — would
hold the keyboard while the core believed nothing did, and `close-window` would close nothing. The report
carries the element, so the watcher keeps the newest one (`unboundFocus`, dropped by any later report) and the
window a scan binds to it is the focus — no read, which a JVM can time out. Failing that, the active app is
asked again once its next arrival is bound.

**A main window moving is a focus report where no other came.** AppKit posts `AXFocusedWindowChanged` and then
`AXMainWindowChanged` as a window becomes key, but an app can post the second alone — Ghostty does, for a click
between two of its own windows — and the keyboard then moves with nothing else to say so. A managed window
becoming main (`WorldObservation.windowBecameMain`) is therefore news when it comes from the active app and names
a window other than the last report's, and even then it is a question, the same read a sheet costs: main is not
key while a panel holds the keyboard. An app that posts both is asked nothing, its focus report having already
named the window.

**A batch is grouped into one lane job per app**, not one per window: the reducer emits placements in layout
order, which interleaves apps, and grouping collapses N lane hops and N enhanced-UI toggles into one. The
enhanced-UI flag is **read before it is written** and restored after — never introduced to an app that didn't
have it, never left off.

**A reconciliation heartbeat is the standing check behind all of it** (`WorldWatcher.reconcile`, every 3 s).
Everything else is edge-triggered, so a missed discovery is a window unmanaged for the life of the daemon,
silently. The list is a window-server query rather than IPC, so being level-triggered costs ~3 ms and no AX
until the two disagree. `Heartbeat` is its own seam beside `DelayScheduler`: a retry terminates and a heartbeat
does not, and one drained by a test's "run everything pending" loop never would. The same list read is what
releases a departed window number (`WindowRegistry.pruneDeparted`): the window server is the one authority on
whether a closed window's fade has finished.

**But it yields to the frame loop** (`WorldWatcher.isPainting`). `CGWindowListCopyWindowInfo` synchronizes
*this process's own* pending Core Animation commit with the window server before it answers, so its cost is a
function of what emira has in flight rather than of how busy the desktop is: the ~3 ms above is the idle
figure, and against a cover committing a frame every 8 ms it has been measured at 450. So the read is skipped
outright while `Motion.needsFrames` is true, which a backstop measured in seconds can afford — a skipped round
costs three more of them, and a round taken mid-transition costs the animation a fifth of a second. Only the
list read yields; registering an observer is AX work on that app's own lane and costs the main thread nothing.
The read is on the main thread and stays there: moving it to a background queue relocates the wait rather than
removing it, since the same per-connection lock is what our own frame commit then blocks on.

**It holds five invariants, not one, and the division is race versus state.** A race resolves itself, so it is
waited out under a budget in the edge plane; a state stays wrong until something asks again, and only the
heartbeat can ask forever. Every app we know is observed — a registration that failed leaves an app deaf to us,
which no edge can repair because a budget must terminate. **Every managed window is watched**, on the same
terms and for a sharper reason: a window whose own registration an app refused has no destroy notification for
the rest of its life, and the rollback that lets one be retried is reached only by a scan. A registration that timed
out lands all the same, so a retry finding it already there has succeeded. **Every report is answered**: a move or a
focus change is reported once, so a window whose app went quiet on the read stays out of place, or the keyboard's
window veiled, until something asks (`WorldWatcher.overdue`, `owedFocus`). Every managed window still exists — the
destroy notification comes from the app, and a wedged app sends nothing. Every on-screen window is managed. The
retry chain is kept in front of the first three as a hurry rather than a repair: it answers a launch race in
milliseconds instead of at the next tick, and running out no longer means giving up.

**The window server is the authority the removal direction rests on**, because it owns the window rather than
the app does — the one witness a beachballed app cannot keep quiet. Absence from `CGWindowListCopyWindowInfo`
is therefore a death certificate, and a stronger one than any evidence the AX paths hold, where silence has a
second reading. Two edges make it safe. It is absence from the list *entirely*, never `isOnScreen`: an ordinary
desktop carries far more off-screen entries than on-screen ones — background tabs, other Spaces, the
Dock — and each is a live window, which is exactly why the *discovery* direction filters on the opposite sense.
And an empty list is a failed read rather than an empty desktop, so it is refused before it can retire the
strip. Removal goes through `vanish`, so a window that closed unheard still gets the succession its
notification would have bought it.

**Off the glass is a question rather than a certificate.** A window the list still carries with `isOnScreen`
false is one of four things: in the Dock, on another Space, a background tab, or ordered out by an app that
posted no destroy — and that last one keeps its entry for as long as its process lives, so absence from the
list never settles it. The reading buys one scan of the app rather than a retirement, and `AXEnumerator`'s join
is what answers, retiring only what AX has stopped listing *and* the window server is not showing. Capped per
window like an unaccounted stray, or a window on another Space costs a scan of its app every interval forever;
what the watcher already knows is in the Dock or behind ⌘H is left out; and emira's own placements never reach
it, a parked column keeping its sliver on screen.

**But AX describes one Space**, the one in front: while an app has a window in native full screen — a Space of
its own — its answer leaves out whichever of its windows are on the other one, alive and unmoved. So a window
whose app has one in full screen is never retired as departed (`WorldWatcher.isElsewhere`); a close still
arrives as its destroy notification, and a death as its absence from the window list. That makes a missed
full-screen reading a lost window, which is why every frame the watcher learns is asked.

**The join judges absence only from an answer that agrees with the list** — an on-screen entry AX did not
describe, or an AX window no entry matches, is what a successor looks like a moment before it can be seen, so
either suspends every departure of that app. **Except a window the watcher has written off**
(`AXEnumerator.Unmanageable`): an entry or AX window refused for `maxReconcileRounds` rounds is one the app keeps
for good — a helper AX never lists, chrome emira declines — and read as a race it would hold every departure
of its app, tab switches included, for as long as it lives. A successor is moments old, so it is never one.

**Drawn is a reading, not an event.** An app can order a window out, or fade it to nothing and keep it, and
posts nothing either way — the faded one is listed on screen at alpha 0 with AX still describing it. So the
watcher reads `WindowListEntry.isDrawn` (on screen, above `invisibleAlpha`) every reconciliation, and once more
`fadeAllowance` after each focus report, when an app hands focus back from a window it is fading out; changes
reach the core as `Event.windowShown`. The second read is behind the same paint gate, deferred rather than
taken mid-transition. `World.isOnScreen` reads the fact for untiled windows only (*Hoisting*), and the veil's
mask reads alpha itself, a window drawn at nothing being in front of nothing.

**The succession wait is a question, not a rule.** A destroyed element is not always a window leaving —
a native tab group carries on under its next tab — so `vanish` holds the *id* until a scan says whether
anything stood in. But that scan is a round trip into the app that just tore the window down, which is
the process least able to answer it, so paying it on every close spends `successionGrace` on windows
nothing could ever have succeeded. It is therefore asked first whether a successor is even possible,
and there are three witnesses. **A scan of the app already out** is the one ⌘W leaves: AppKit makes the
group's next tab main before it destroys the closing one, so `AXMainWindowChanged` names an element the
registry does not know and its scan is out when the destroy lands. Another entry of the app on this
window's own frame — a synchronous read of a list emira already holds — is a background tab last shown
where the group stands, which stops being true the moment emira moves the group. And a *newly made* tab
is described by AX before the window server lists it, so an app whose last scan could not place
everything keeps the wait regardless. With none of them, the id retires at once. A window number outlives everything a window does short of closing,
**native full screen included**: the window goes off screen and changes frame across that transition and
keeps its number, while the full-screen-sized and menu-bar-height windows the transition mints and
destroys around it are the ones that come and go. The set is layer-0 only, so a level change would read as a
death as surely as a close does — and nothing a managed window goes through changes its layer, **Mission
Control, App Exposé and a Space switch included**, which matter more than full screen because they last as
long as the user holds them.

**A death certificate arrives late; a departure notice arrives early.** Absence from the window list settles
what happened, and on a slow quit it settles it hundreds of milliseconds after the window left the screen —
long enough for the strip to sit open around a window nobody can see. LaunchServices publishes the departure
first, and publishes it as an *edge*: `activationPolicy` becoming `.prohibited` is the app saying it can no
longer be activated, and `isHidden` is ⌘H, which nothing else reports at all. Both are watched per app
(`AXObservationSource.observeApp`), and they divide by what comes back. A departure retires its windows
through `retire`, with no succession to scan for — the process that would have produced one is leaving — and
leaves the *app* tracked, so a `.prohibited` that was not a quit costs one reconciliation rather than going
unmanaged. A hide only borrows them: they leave and return on their own pair (`windowHidden`/`windowUnhidden`)
and the unhide returns exactly that set, minus anything the Dock already held. Neither displaces `appTerminated`, which stays the whole signal
for a fast app that reaches its own death without ever saying `.prohibited`.

**Which apps get asked is two questions, and the wider one needs evidence.** `WindowSource.applications()`
sweeps `.regular` apps only: accessory and prohibited processes outnumber them by an order of magnitude, most
never own a window, and several are a browser's renderers — whose trees are what "touch as little of the tree
as possible" is about. But an accessory app may still put up an ordinary window, and that window is tileable
like any other. So `target(for:)` resolves a *single pid* and admits `.accessory`, and only reconciliation's
stray path calls it — where the window server has already named the pid, which is the evidence that makes the
wider question affordable. `.prohibited` stays out of both (it can never be activated, so its column could
never take focus), as does the daemon's own pid: emira is itself an accessory app. An app reached this way
lands in `apps` and is observed from then on, so the route is paid once rather than every interval.

**An app's key is its bundle identifier, or its executable's path where it has none** (`appId`,
`AppId.swift`). A bare binary run out of a build directory is `.regular` and puts up ordinary windows, so
having no bundle is no reason to leave it unmanaged. The path is unique and survives a relaunch, and a bundle
identifier admits no `/`, so the two spellings cannot collide and the key alone says which way back to the
app on disk — what the guide's names and icons need. It is the core's `bundleId` and what `app-id` matches.

**`alreadyOpen` is provenance, and every seam a scan request crosses has to carry it.** A window emira
watched open is snapped onto the first preset and followed to the workspace a rule sends it to; one it met
mid-life keeps the width it already has and moves nobody's desktop. Only a birth notification says the
former, so `appLaunched` and `windowAppeared` are the only two scans that mean it — boot, reconciliation
and the destroy scan all mean the latter, since what provoked each of them names no arrival. It therefore
travels with the scan *request* rather than being decided where the report is absorbed, and that includes
the scan coalescer: several requests for one app merge into one answer whose windows nothing can tell apart,
and they merge toward "met already open", the only one of the two mistakes that leaves a window the user
was already using where they put it. The scan already in flight is one of those requests — what its replay is
left to announce is precisely what that scan missed — so the merge runs over it as well as over the ones
coalesced behind it. Attempts merge toward the lowest: a request is owed the whole budget, and a retry landing
while a scan is out is still the race and keeps its place, or a chain colliding with its own watch retry never ends.

**But a met-kind scan does not make a newborn window met.** An app slow to list a new window — a JVM's prompt —
loses the race to the heartbeat's stray scan, and read off that scan's question its rules are never asked: a
prompt that should float, tiled. So the window's own age answers first (`WorldWatcher.isNewborn`): the boot scan
records the highest window number the window server had issued (`bootWatermark`; numbers are issued in order),
and a window numbered above it that the heartbeat has not yet seen standing unmanaged for a round is an arrival,
whichever scan found it. A window open since before boot — another Space, an agent's settings — is met as
ever, and so is one that stood a round on the glass unmanaged, which is the case the merge rule protects.

**Observers speak `WorldObservation`, not `Event`.** Four cases decide the type: "a window appeared" is not a
window we can name (the notification carries an element with no window number, so the response is a re-scan),
"a window moved" is not a frame (AX never says where to), and a mouse-up is not the end of a drag — the window
under it goes on being resized by its app for some milliseconds afterwards, so the release is held until the
frames stop arriving — and a frame change with no hand near it at all is not an event either, since the only
news in an app placing its own window is where it came to rest. All four responses are policy, and the last
three are why the watcher owns a clock: a `WorldObservation` is a fact about the desktop and an `Event` is one
the core can act on, which for anything the truth plane answers late is a fact that has to wait for its own
answer.

**The cover is the display, not the working area.** Our overlay is `.floating` (level 3), and everything above
it — the menu bar at `.mainMenu` (24), the Dock, a notification banner — composites on top of it whatever it
holds. So the base carries none of them: `SurfaceCapturer` drops every window whose `SCWindow.windowLayer` is
above `Overlay.level`, and there is nothing left in the cover to double with the live chrome. That is what lets
the cover be the **whole display**, and it has to be: a window's shadow reaches past its own edge, so a cover
stopping at the strut cuts every top-row stand-in's shadow off along the menu bar's lower edge — and shows, in
the band above it, the real windows' shadows from wherever they have already teleported to. The **guides** are
still inset (`GuidePanel`), and so is the strip. The struts reach the core on `Event.screensChanged`, beside the
frame they inset, so a display's guides and that display's strip are laid out against one number: the invariant
holds only while the two agree, and it is stated per monitor. Which is why the daemon reads the display set
**once** and hands that same array to both — `NSScreen.visibleFrame` is live, so a second read for the core's
copy would let a Dock that moved in between inset one by one number and the other by another, and adoption can
be held back for as long as a broken config file takes to fix. A display's **identity** has one reader for the same
reason (`ScreenGeometry.displayId`): the `MonitorId` the core keys a strip on, the `CGDirectDisplayID`
ScreenCaptureKit films from and the `NSScreen` the overlay covers are one number under three names, and a
second reader with its own fallback is how they quietly stop naming the same display.

**A stand-in casts the shadow macOS would have cast, and there are two of those.** A window's drop shadow is
not part of its surface, so a stand-in synthesizes one — and macOS draws a key window's and every other
window's, which are not variants of each other: σ 20 against σ 8, dropped 17.4 pt against 6.5. One shadow for
both is a halo on whichever it was not chosen for, worst in the outer gap above a top-row window, where the
difference between them is fivefold. `WindowShadow` holds the pair and `LayerBinding.isFocused` chooses;
`TransitionSession` records the focus its layers were minted under, so a window a retarget sweeps into a
raised cover agrees with the rest of it rather than reading focus afresh. That is the focus the **stills were
filmed under**, which is the desktop the cover has to match; where focus ends up is the closing cross-fade's
business. The settings mock reads the same pair through `PaneLayer`, at `k`.

**A fast frame is smeared, not strobed.** At 60 Hz a spring at its peak moves a stand-in a hundred points
between one still and the next, and a run of crisp stills that far apart reads as a strobe. So a stand-in whose
step since the last frame passes `Smear.minStep`, and whose smear would be more than a softened edge
(`Smear.minSigma`), carries a `CIMotionBlur` for that frame, along the step and over `[animation] motion-blur`
of its length — the shutter of a film camera, integrating the motion a single frame covers. The σ on screen
lags a rising step by `motion-blur-attack` and follows a falling one at once: a spring from rest is at full
speed within two frames, and a smear that arrives as fast reads as a switch, while the settle must stay crisp.
The lag runs over a frame and never over a pause: a gap longer than `Smear.longestFrame` — a stand-in settled
under a cover that the next scroll extends — ends in the first frame from rest, not one long frame. The smear
is the shell's alone: `SmearLayer` differences consecutive placements, so no velocity crosses the plane
boundary and the core's `setLayerFrame` stream is unchanged. The filter is Gaussian with its radius in **layer
points**, drawn only inside its own layer's bounds — hence the pad around every stand-in, the room it draws
into, sized for the longest smear *and* the widest `WindowShadow.reach`, since the filter would clip the
shadow too — and its cost is the window server's, per layer and nearly flat in the radius; a stand-in outside the
host is culled, filter or none, and the pad's area costs nothing. It comes off entirely below either threshold
rather than idling at zero, because a still at rest must be bit-identical for the cross-fade and any filter at
all is an offscreen pass. Two things are not steps: the rect a layer is built at, which is where its still was
filmed and, for a parked window, a nub in a corner the core teleports it away from in the raise's own frame;
and a reappearance after `hideLayer`. **The mock desktop smears through the same object** (`PaneLayer` hosts a
`SmearLayer` at the mock's scale), which is what makes the two keys settings that preview themselves rather
than mimed ones — and it renders a frame once: under a running clock a retarget leaves the drawing to the
tick, since a second render of one frame is a step of nothing and would drop the smear for a frame.

**One of every display-shaped thing, per display.** An `Overlay` + `Reconstruction` each (its own frame, its
own backing scale, its own base capture), a `GuidePanel` + `Guide` each (these carry the struts), an
`SCKCapturer` each. Three seams
carry the plural:

- **`CoverSurface` is one display's layer tree; `CoverPlane` is all of them, plus the frame boundary and the
  route.** The `CATransaction` lives on the plane (`Compositor`), because with N surfaces a transaction
  wrapping one of them is not a frame — two displays blitting inside two transactions are two frames, and the
  strips on them shear apart by exactly one refresh. The route is `[LayerId: MonitorId]`, recorded at every
  raise and extension: the cover calls name their display and the layer calls do not, so the per-frame path
  routes on what it already carries.
- **A raise fences on its own display, and a dismissal takes down its own cover.** `coverOnScreen(m)` entitles
  the reducer to teleport the windows *that* cover shows, so it is owed by that surface alone; a fence that
  never fires leaves the report unmade and that display's hold deadline to rescue it. A fence firing twice is
  dropped, as is one from a superseded raise — the generation idiom `Overlay.fadeOut` already uses, kept per
  display.
- **A batch goes to the capturer whose screen its cover is over.** A base is a photograph of one screen, so a
  head batch owes exactly one — its own — and a second display costs an ordinary transition nothing, neither a
  base nor the `SCShareableContent` fetch that comes with it. The still is not per display
  (`SCContentFilter(desktopIndependentWindow:)` is display-independent, and comes back at the scale its window
  is drawn at, whichever capturer asked), but a window owed by two covers is filmed once *per cover*, each
  batch being its own cover's. Photographing and cutting out of the base are one list
  again for the same reason: the windows a cover shows and the windows its own base must not contain are the
  same set. That binds the **content read** and not just the filter over it — `isOnScreen` is no more a
  liveness test here than it is for the registry above, and a scoped window the read omits is neither filmed
  nor cut, so it stands frozen in the base while the cover travels around it. The short
  `onScreenWindowsOnly` answer is taken while it carries every window the cover was scoped to draw, and the
  whole list is read when it does not. The hole has three members the film list cannot name. A window management has let go of is on the
  glass for the length of its fade, and the close that let it go is very often the edit opening the cover — so
  `WindowRegistry` keeps every forgotten number as _departed_ until reconciliation finds it unlisted, and a
  head batch cuts them all (`BaseRequest.departed`) while filming none. The parked windows a tarp is drawing
  over are cut too (`BaseRequest.concealed`), or a cover would show the nubs the desktop hides. And everything above `Overlay.level`
  is cut whatever it is: the cover cannot hide the menu bar or the Dock, so a copy of either inside it could
  only double with the live one. **And the batches asked for in the same turn**, which grow the cover before
  it is up (`baseCuts`): the boot scan adopts a window per event and the core asks for a batch per window, so
  a base cut for the first alone carries every other window frozen under its own sliding layer. The
  capturer puts a turn's batches on the wire once the turn is over — when a task would have started them
  anyway — and each batch keeps a grab of its own.
- **The photographs are one store, and a cover's hold on one is an entitlement.** A window two covers show is
  released by the last of them, so one cover coming down cannot blank a layer still on screen on the other
  display — and what that last release drops is the entitlement, not the photograph. A head batch that ends
  without its base abandons **its own** cover — `coverUnavailable(m)` — and the other screen's keeps running.

A surface builds a layer for every binding it is handed, and every binding it is handed is its own: a cover
belongs to one display, so the session that minted them named its monitor. A guide draws only the strips its
own monitor owns. Both are the same rule: a per-display thing asks a per-display question.

**`HoistPanel` is the exception, and the mouse is why.** A hoist has to take the clicks that land on it and
pass on every click that does not, and no single window can do both: a fully transparent region of a
non-opaque window swallows a click rather than passing it through, and an `NSView.hitTest` returning `nil`
swallows it too. The only region the window server routes on is a window's frame, so the frames have to be
the hoists — one window each, built on demand rather than at launch, behind a `HoistSurface` seam for
`CoverSurface`'s reason: the release fence above it is policy with races in it and the window below it is not. What it needs from a display is a
backing scale and the flip line, which `syncDisplays` hands `HoistPanels`; a reconfiguration rebuilds every
panel, and the plane re-applies the last set itself, since the core has no reason to re-emit one that did not
change just because the screens did. The shape pays twice more: `hasShadow` is then macOS's own shadow around
the float's silhouette rather than a synthesized approximation, and a panel carrying neither
`.canJoinAllSpaces` nor `.fullScreenAuxiliary` belongs to the Space it was ordered in on — which is the whole
of "do not follow the user into a full-screen app", with nothing observing Spaces to get it wrong.

**`ScrimWindow` is one window per display, which is the opposite shape and the opposite reason.** A scrim
takes no clicks at all (`ignoresMouseEvents`), so it is free to be one surface — and one surface is what
makes its occlusion exact: its mask holds one shape per see-through window, and every other window on the
glass comes out of that shape, so a window in front of a see-through one takes its own overlap away with
nothing reasoning about z-order. Per-window veils ride in those layers' opacity, so the window stays at
`alpha 1` and one surface serves any number of windows at any number of strengths.

Levels, top down: `GuidePanel` at `.floating + 2`, `HoistPanel` at `+ 1`, `Overlay` at `.floating`,
`ScrimWindow` and `TarpWindow` at `− 1`. A hoisted float is over the cover, because a float that stays on top through a
scroll is the point, and under the guides, because they answer *where am I* about the desktop the hoist is
part of. A scrim is under the cover because a cover must hide it outright: the reconstruction carries its
own transparency (`Reconstruction.veil`), and a scrim left showing would tint it wherever a real window
stood before it teleported. A tarp is under it for the same reason: the cover draws the corner itself.

**The menu bar is the exception, because it is one item for a desktop of several.** `StatusModel.title` is a
single character and goes to the address the user is on; the rest go to the tooltip after it
(`StatusModel.elsewhere`, in enumeration order). One display leaves that string exactly what it was, which is
the absence of the others doing the work rather than a branch.

**The set is reconciled, not fixed.** `ScreenWatcher` folds
`NSApplication.didChangeScreenParametersNotification` into one reading of the displays, and the daemon's
`syncDisplays` matches the machinery to it: keep what still describes its display, build what does not,
retire the rest, and hand the result to the two containers that route by display (`Compositor.setSurfaces`,
`CaptureService.setCapturers`). Everything holding *those* — the executor, the runtime — is wired once and
never rebuilt. Four things follow:

- **Kept only on exact geometry.** A window frame, a base placement, a backing scale and a
  `CGDirectDisplayID` are all fixed at construction, so a display that merely changed resolution is as new
  as one just plugged in — and a moved flip line makes every display new, since every overlay frame is
  measured from it. Rebuilding is the cheap, boring option and it removes a whole class of half-updated
  state.
- **A retired surface stops being routable with its layers**, and its raise and dismiss generations move, so
  a fence or a fade still in flight on it reports nothing. A retired capturer's **base** goes with it: a
  photograph of a screen is the one thing in the store that cannot outlive its display.
- **The core takes every cover down first** (`State.setMonitors`), so each dismissal reaches the surface
  that raised it rather than one already replaced.
- **One clock, re-homed.** The fastest display can change or be unplugged, and a `CADisplayLink` for a
  screen that has gone never fires again, so `DisplayLinkDriver.retarget` invalidates and rebuilds — a
  transition in flight loses at most a frame.

**A display that leaves must still cost its own screen and no other**, in the window between macOS reporting
the change and anything acting on it. A departed display's capturer can produce no base at all and its
overlay fences a raise on a display link for a screen that is gone — so a head batch owing it a base would
abandon every cover, and a report gated on its fence would never come. Both consult a live `isAttached` and
leave it out. A dismissal is not gated that way: taking a cover down is always safe.

**One frame clock, on the fastest display attached.** `dt` is real elapsed time and the springs are analytic
in it, so a 60 Hz screen fed at 120 Hz simply drops frames while a 120 Hz screen fed at 60 Hz is visibly
under-driven — picking the fastest means nobody is ever the latter.

**What a second display costs.** An ordinary transition: nothing. It is covered, photographed and animated on
the screen it happens on, and the other display keeps its live pixels, its own scroll and its own cover's
schedule. Two covers at once cost two bases and two `SCShareableContent` fetches, which cannot be shared (the
type is not `Sendable`) — the honest price of two transitions, paid only when there are two.

**A raised cover holds `alpha 254/255`, one 8-bit level short of opaque**, because two lines sit near 1 and it
must be under both. A window at full alpha marks everything beneath it _occluded_, and an occluded app may stop
feeding a separately-composited plane. And the window server treats any alpha that rounds to 255 as opaque and
composites nothing beneath it, so a cover held there dissolves through black onto the desktop it was standing
over, and a playing video under it comes back dark. Any alpha below 1 clears the first line; only a whole level
clears the second. The price is that one level of what is beneath can reach the glass, on the starkest content,
while the real windows teleport.

**Hotkeys consume.** An `NSEvent` global monitor is available under the AX grant but cannot swallow the
keystroke, so `alt-h` would scroll the strip _and_ type into the focused app. Hence Carbon, for every chord it
can express — which is every chord without `fn`. **`fn` is not in the Carbon registry's vocabulary at any
width**: `EventModifiers` is a `UInt16` ending at `rightControlKey`, and `RegisterEventHotKey` matches on that
width, so a wider word carrying an invented fn bit registers with `noErr` and then answers to the _unmodified_
key — `fn-h` taking plain `h` from every app on the machine. `carbonFlags` returns `nil` rather than let that
reach the registry, and `SplitHotkeyBinder` routes the chord to `FunctionKeyTap` instead: a consuming
`CGEventTap`, created lazily so a config without `fn-` never makes one, and running **on its own thread**. That
last part is what answers the objection this paragraph would otherwise raise against a tap — matching reads a
locked snapshot and the hop to the main actor is `async` and happens after the decision to consume, so a main
actor blocked on AX cannot stall a keystroke. It needs no grant beyond Accessibility. A swallowed press is
remembered by key so its release is swallowed to match: `fn` is usually let go first, and a release matched on
the chord again would miss and hand the focused app a key-up whose key-down it never saw. The cost is a rule the
grammar has to carry: macOS marks the arrows, the F-keys and the nav cluster with the fn flag whether or not fn
is held, so `fn-left` would match the bare left arrow and `KeyChord.parse` refuses it by name. A hotkey manager is
an event **source**, not an effect — it belongs beside the socket server, and `Config.keys` is a value the
reducer never reads. **There are no default bindings**: a registered chord is taken from every application on
the machine, so a default is emira confiscating a keystroke nobody asked it to. That is also what puts `exec` in
the vocabulary — what emira takes, it must be able to give back.

**IPC is one `Request`, one `Reply`, then close — except `watch`.** Versioning is a **probe, not a decode**:
`version` is a flat top-level `Int` on both messages and `Wire.probeVersion` reads it _before_ decoding, so a
peer from another build gets a sentence instead of an undecodable envelope. `Reply.state`, `Reply.desktop` and
`Reply.presentation` carry **opaque JSON**, so a CLI one release behind still prints what a newer daemon sends. The state dump and
`watch` are **reads**, answered out of band straight off `Runtime.state` — safe _because of_ invariant 4, since
the socket's main-actor hop always lands between pumps. All socket I/O runs on one private serial queue; the main
thread never blocks on a client. The idle deadline bounds a peer that never speaks or never drains its reply,
never a request already accepted — an answer owed is delivered however long the hop to main takes, because how
busy the daemon is was never the peer's doing.

**`watch` is the desktop for someone else to show.** A bar or a script gets `DesktopStatus` — per display, its
name, the shown workspace, its columns named the way the names guide names them, pins; focus; the occupied
workspaces; and `moving` — as one line of JSON on connect and another whenever it changes. The name is read
off `State`, never asked of AppKit a second time, so it is the name a `[[display]]` block matches. It is a public contract with its
own `version`, which is why it is not `State`, and it carries **discrete facts only**: no frame, offset or
title, so a command costs a watcher about two lines (the change, then `moving` settling) rather than one per
tick. Every line is a whole snapshot, and that buys the transport its two rules. **A slow watcher is sent the
newest line, never every line** — one line waits per watcher and a newer one replaces it, finishing only a line
already begun. **A watcher is counted from the moment its request is read**, not from its first line, so a
change landing during the hop to main is published rather than lost; `DesktopPublisher` builds nothing on a
drain nobody is watching. The connection is exempt from the idle deadline, and a watcher leaving is heard when it
happens: end of file on its read side, told apart from a half-close by a zero-byte write, which only fails for
a peer that has gone.

**`watch presentation` is where windows are drawn, which mid-transition is not where they are.** The reals
teleport once a cover is on the glass, so anything outside emira that reads the window server's list to draw
beside a window — a bar casting window shadows into its strip, a border — draws beside a window nobody can see.
`PresentationStatus` is the other half of that read, and it is spelled in the window server's terms so a reader
needs to know nothing about emira: per window its `kCGWindowNumber`, its bounds as `kCGWindowBounds` (global,
top-left), an alpha, whether its stand-in casts the key window's shadow, and its corner radius. A window listed
stands where it says; one not listed is where the window server says; an empty list hands the reader back to the
window server. `CoverPlane.drawn` answers it: every binding of every cover that is up — from the raise to the
*start* of the dismissal, since the fade is a picture of the truth — after its displacement and the pinch's
scale, at opacity `0` for a window with no stand-in, whose real is behind the cover all the same.
`PresentationPublisher` asks after every presentation run (`CompositingExecutor.onPresented`), so it runs at
the frame rate and is silent at rest, and builds nothing when nobody is watching. **Watchers are counted per
stream** and each is sent only its own, so a bar reading the desktop is never woken by a frame.

**The socket path is checked, never trusted.** `$TMPDIR/emira.sock` (per-user and `0700` by construction,
reboot-cleaned, short enough for `sun_path`), overridable via `EMIRA_SOCKET`. Bind only if nothing is there, or
if it is a socket we own with nobody answering. A regular file, another user's socket, or a live daemon is
refused **without deleting anything**.

**Teardown's order is the daemon's**, and it needs one thing from `WorldWatcher`: _our own writes are
observations_. A live watcher answers each cascade move by re-placing the window on the strip being dismantled,
and the two fight until the deadline. So every event source is silenced first — a latch on delivery, not an
unregistration of live `AXObserver`s.

**Both grants are required to _start_; only Accessibility is required to keep _running_.** Screen Recording
being non-fatal is the right response to macOS revoking it under a live daemon — killing the window manager
there would strand every parked window at its 1 px nub with nothing to put them back. Two asymmetries drive the
onboarding code and are easy to mistake for bugs: `AXIsProcessTrusted` answers freshly every call, while
`CGPreflightScreenCaptureAccess` is **cached for the life of the process** — which is why onboarding relaunches
the daemon's own executable with `--probe-capture` (same binary, same signature, same bundle identity, which is
what TCC records against) and why `GrantRow.refreshed()` is monotonic. And a grant given to a _running_ emira is
only half a grant, so onboarding ends in a deliberate restart rather than proceeding.

**The settings window is a target of its own, and the shell only raises it.** `EmiraSettings` sees the config
and the geometry; `ImportFenceTests` is what makes that a fact (§3). Four things cross the boundary: the shell
hands over the file's text, it is handed back text to write, it tells the window when the file changed
underneath it, and it is told when the composition has come off the screen. **Text to write and the window
closing are two crossings and not one**, because a caller told the window is gone is entitled to let go of it,
and a save leaves the window up.

- **The composition.** A scrim over **every** display — `NSVisualEffectView` at `.hudWindow` with
  `blendingMode = .behindWindow`, dimmed, at `CGShieldingWindowLevel() − 1` so it covers the menu bar and the
  Dock. `.underPageBackground` and `.windowBackground` are opaque and render as flat black with the blur
  working perfectly behind them, which is a silent failure and therefore a decision rather than a taste. The
  mock monitor and the control slab float on the scrim of the display holding the pointer.
- **It is set down on the desktop and lifted off it, and those are one animation run in either direction.**
  The whole composition dissolves while the stack it carries travels the last 4% of a zoom, from just above
  the glass on the way in and back above it on the way out — an arrival that reads as an object placed on the
  desktop rather than a window that appeared over it. The curve is symmetric, so the exit is the entrance
  backwards and not a second animation that happens to take the same time; a scale *above* one is what makes
  it a placement, since below one the same motion tells the opposite story. **A scrim cannot zoom** — its
  edges are the screen's, so a scaled one would show desktop down one side and crop the other — which is why
  the travel belongs to the stack and the dissolve to everything. `Stage` is that stack as one view: the
  stacking arithmetic, one transform about one centre, and a click in the space between the monitor and the
  slab still reaching the blur it looks like. Reduce Motion keeps the dissolve and drops the travel, which is
  what the preference asks a zoom to become rather than what it asks to be removed.
- **The preview is the reconstruction's projection at a third scale**, after the cover and the guide. One
  scalar, `k`, applied in `Projection.mock(_:)` and nowhere earlier: `LayoutMetrics` is built against the
  display's **true-point** working area and `naturalFrames` answers true-point rects, so an 8 pt gap is 8 pt of
  a real screen rather than 8 pt of a mock. A window's corner, its title bar and its stoplights are real
  dimensions projected the same way, or the chrome drifts from the layout at every other `k`. **A guide on the
  mock is the daemon's own renderer**, handed that same `k` as its `scale` and the mock's own pictures and
  words through `GuideSources` — so the preview is the guide seen smaller rather than a second drawing of it,
  and `GuideFrame` is only what a host owns: the drawing it was handed, and where the panel goes.
- **A `Scene` is the set and a `Take` is the script over it**, keyed per **setting** rather than per section.
  The script is empty for most of them: a setting that *is* geometry re-derives with nothing playing, and a
  script is for behaviour — `focus right` has to happen for `focus.system-events` to mean anything. Several
  takes share one scene, so crossing between two settings in a section costs nothing at all. `Catalog` maps
  setting → take, and every schema entry must have one or be named on `notDemonstrable` with a reason —
  and what is kept short there is the reasons, not the keys, since one motion the mock cannot show may
  have a table of dials.
  **The draft is an input to the catalog**, because a script's shape can be the value: a ladder take walks
  one beat per rung, so three widths typed is three beats and five is five, and a spring dial's loop is
  paced by the spring being edited (`Take.paced(by:)` over §8's own settle arithmetic). And a take
  answering `nil` means **hold the stage**, never cut to the section — a row with no picture must leave
  the setting above it on screen rather than tearing the mock away from it.
- **A setting that fires on an event is asked on the event, never held as an invariant.**
  `mouse.follows-focus` sends the pointer *when focus moves* — one `CGWarpMouseCursorPosition` — so
  `PreviewModel` asks it where focus has just changed and parks the cursor there. Asked every frame
  instead it stops being that setting and becomes "the cursor is always in the middle of the focused
  window", which pins the hand through every take that carries one: a scripted travel never appears to
  move, and a script walking a cursor to a window's *edge* holds it at that window's centre until
  something else takes the pointer over. The same reading applies to the fold itself — focus answering a
  hover is folded at every beat and not only at the end, because a command back to the window a hover
  already left is a focus change, and one the fold cannot see is a pointer that is never sent after it.
- **A script says what happened; the draft says what it did.** A beat asks for a cursor to be hidden, an
  event to be honoured, a swipe to carry, a tick to be drawn, a column to grow by a third of a screen —
  and `mouse.hide`, `focus.system-events`, `mouse.trackpad-scroll`, `layout.resize-detent` and the geometry
  decide. That split is what makes a rung whose answer is "nothing moves" a *refusal* rather than a preview
  that has stopped working, and it is why `Cue` has two states. It is also why a take may stage its own
  premise where a value the *user* owns would otherwise decide what the demonstration shows: a detent is a
  distance to the screen's edge, so `Scenes.detentPair` spends explicit widths rather than the draft's
  ladder, and the first press completes and the second catches whatever `width-presets` says.
- **The cue names the cause as a command**, spelled the way `[keys]` spells one — `focus right`, not
  `⌥L`. A chord is a fact about one user's keyboard and unreadable to anyone who has not bound it; the
  verb is what the beat is about, and it is text the reader can go and type. The exception is
  `focus.system-events`, whose whole subject is focus emira did *not* cause: there is no command to name,
  so it keeps `⌘⇥`, and the badge reading a foreign chord is itself the distinction. The spelling is held
  as a `String` because the import fence keeps `Command` out of `EmiraSettings` — `CueTests` parses every
  one back and checks it re-emits unchanged, which is where the two vocabularies are pinned together.
- **Three house rules are load-bearing in code**, and the comments that cite them say so by name.
  **Two motion vocabularies, never mixed** is why the camera has its own fixed curve in `CameraTravel`
  and the desktop has the draft's springs in `PreviewMotion`; a sludgy `movement.stiffness` must not be
  able to hide behind an equally sludgy lens. **A hand is not a spring** is `PreviewState.travel`:
  direct manipulation is modelled as a linear tween the view draws exactly, a warp is a jump because
  `CGWarpMouseCursorPosition` is one, and only machine motion springs. The rule is about the hand as an
  *input* — `scrub` and `dragEdge` track it 1:1 with nothing in between, and must. A hand being
  **animated** is the opposite case and takes `PreviewModel.reach`, the minimum-jerk profile a person
  reaching for something actually traces: a scripted cursor at a constant speed sets off and stops dead
  inside one frame, and what that reads as is a cursor that teleported and then slid. **Legibility is bought with
  the camera, never with a lie** is why `Camera.frame(containing:display:)` only ever *grows* a subject to
  the display's aspect, so a shot always contains whole the object the value is measured against — and
  why nothing on the mock is ever drawn larger than it is. What that object is, is the setting's to say:
  for a gap it is the two **edges** the number holds apart and not the two windows they belong to, which
  is what puts both gaps at the same push-in. **Life size is the
  ceiling**, and `Camera.maximumScale` is where the rule stops being a resolution and becomes arithmetic:
  no camera may draw one real point as more than one mock point. A gap is a length judged by eye — that
  *is* the demonstration — so at the cap a 40 pt gap is drawn at 40 points and the number in the field is
  the thing on the screen. The one framing allowed closer is the *minimap's* own panel, and it is allowed
  because nothing read at it is a length: `content` is what a tile draws and `span` is how many there are. A
  gap is points, and it is framed by `guideCorner`, which keeps the cap — and so is the whole names guide,
  every part of which is type, so its close shot *lands* at life size and `font-size = 12` draws twelve
  points. `guidePanel` frames the panel and nothing around it: the ceiling is what decides how close a shot
  ends up, and a margin would be a second framing rule quietly overriding that one.
- **A close framing and a life cycle are exclusive.** A lens pushed in on a guide that is not up frames the
  wallpaper where one would be, so a loop under it pulls the shot out and back every few seconds with the
  setting off screen for most of its own demonstration. The two settings whose subject *is* the life cycle —
  `enabled` and `duration` — play it wide; every other guide setting is geometry, so it is a still take with
  the guide up for as long as the pointer is on the row, re-deriving under the hand. A life-cycle loop is
  paced by the *guide it is about*, and lowered by that same number, so it always ends with that guide gone.
  The exit is the daemon's own `GuideFade` and not a second opinion about it: instant up, 350 ms down, run
  on the renderer root's opacity in both hosts.
- **The camera is a `Rect` inside the monitor's clip**, and a property of the *setting* rather than the
  section. `Projection.camera` is what `mock(_:)` maps through, so one number carries a push-in through a
  title bar, a corner radius and a shadow together; the bezel never moves, because a slab that grew would
  fight `Stage`'s own placement zoom. Crossing from `column-gap` to `window-gap` is then a pan, and the pan
  is the difference between the two settings: the same shot at the same distance, a right angle apart —
  the seam *between* two columns, and the seam *inside* one at a window's height centred on it.
- **The window says two things about the desktop, and both are answerable.** The **ring** is a claim that
  focus is part of what a setting is about, so `Take.showsFocus` turns it off for the six on the Layout tab
  that are pure geometry — a gap is the same number whichever window is focused, and a blue border on one
  of them is a subject the setting does not have for the eye to follow. The **mark** is `Mark.Drawn`, and
  there are exactly two: the gutter an outer gap holds open, filled, which at `0` collapses to the hairline
  that makes the row legible before anything is typed; and the flush tick, granted only where a column edge
  really has landed on a viewport edge. A gutter is drawn as a washed region inside an accent outline, and
  the wash is **measured**: it lies on the user's own desktop picture, so `Wallpaper.luminance(of:layer:)`
  samples the strip it covers and it flips black or white — the same question the mock menu bar asks, for
  the same reason. That is not a second accent; an accent stripe on an accent-coloured wallpaper is a
  stripe nobody can see.
- **A pane is one image.** `MockContent` draws a window's whole interior — band, stoplights, the app's icon
  and a suggestion of the app — in Core Graphics at true-point sizes rasterized at mock scale, and the pane
  paints that still into whatever rect it now occupies. The still is taken **on arrival and never in
  flight**, which is what the compositor does with a screenshot and what makes `animation.window` a
  `contentsGravity` rather than a second mechanism; the 80 ms cross-fade when it is taken again is the app
  catching up. The guide borrows the same image where `guide.preview.content = stills`, which is the
  relationship the real guide has with the real cover rather than an imitation of it.
- **The panel is a fold, and the exception is a list rather than an omission.** Rows come off
  `ConfigSchema.settings` filtered by section; a bespoke surface has no `kind` for `ControlFactory` to switch
  on, so each editor it gets is written — `OuterGapsControl` is four edges on one row because the file spells
  one value five ways and four rows would say the opposite, and `KeysEditor` is the other.
  `BespokeEditors.notEditable` names the two with no editor and why, and `BespokeTests` requires one or the
  other. Both protocols exist for this: a `PanelRow` shows a draft, a `SettingControl` is a `PanelRow` that is
  exactly one setting.
- **`[keys]` is the editor that is a whole surface.** `KeysEditor` is one `PanelRow` owning its
  own children, which it reconciles against the draft — the slab rebuilds rows only when the section changes,
  so a surface whose length moves under `show(draft)` has to manage that itself. A binding is two capsules
  reading as one phrase: `ChordBubble`, whose modifier chips and key popup stay live while `ChordRecorder`
  listens for a press, so a chord is reachable by hand or by pressing it; and `CommandBubble`, a verb popup
  plus whatever `Verb.Argument` asks for — the one `switch` over `Argument` in the package, which is
  `ControlFactory`'s rule one vocabulary over. **The draft stays the authority on what is legal**, and the
  editor is the authority only on what may be *offered*: two spellings of one chord are one hotkey, which it
  catches on `KeyChord` and marks on the capsules that disagree rather than letting the file refuse the whole
  edit from the foot of the panel.
- **Reconciling the rows is two claims, and the second one is about the view hierarchy.** Matching a binding
  to a row it already has keeps the *object*; moving that row with `insertArrangedSubview` keeps its *place*,
  because taking a view out of the hierarchy ends any editing session inside it and a stack rebuilt whenever
  the order moved would cost the user the line they were typing. That is what makes the arrangement free to
  change: the half-built row opens directly under the button that made it — not being in the file yet, file
  order has no claim on where it sits — and on commit it joins the bound rows and takes its place among them,
  still the same row.
- **The argument well is a fixed budget, and `rebuildArgument` is where that is enforced.** The bubble's width
  comes from the row, so a control sized by its own content would leave the engine a layout with a required
  constraint to break — and it breaks both ways: a verb with no argument collapses the well and strands the ⊖,
  an address popup sized to `previous-non-empty` rather than to what the row is showing overruns it and the ⊖
  is drawn over. So the well guarantees the precondition its own constraints depend on rather than five inits
  each remembering it, and tells the control it may compress. A truncated word is a control that still works;
  a broken constraint is a row whose remove button is somewhere else.
- **The panel says it has more in it twice, and neither is a scroll bar.** Its scroller is half a row
  short of a whole number of them, so a row is always cut by the bottom edge rather than sitting flush
  with it — content, not chrome, and it survives someone who has turned scroll bars off. Over that, a
  gradient mask on the clip view dissolves the end that has more into the blur behind the slab, and
  **only** that end: both ends of a list that fits fade not at all, which is what makes it an
  affordance rather than a gradient. `ScrollFade` is the arithmetic and is tested; the layer is
  plumbing over it. The half is taken off the panel's height rather than added on — the mock, the gap
  and the slab are one centred stack, already close to a scaled display's height. Two inputs feed it
  and both are observed: the clip view's bounds for how far it is scrolled, the document view's frame
  for how much there is to scroll, which settles a layout pass after the rows go in. The mask is
  rewritten on every pass rather than when a remembered value moves — the layer is the fact, and a
  memory that says "already correct" while nothing is installed is a fade that never appears.
- **A section becomes a tab when it has something to show** — a setting, or a bespoke surface with an editor.
  `keys` carries no setting at all and is a tab entirely on the strength of its editor; `windowRules` has
  neither and is not one. There is no springs section either: the four spring tables are eight advanced dials
  of `animation`, because a tab whose every row is behind the disclosure opens on a triangle and nothing else.
- **A section whose main surface spans sub-tables is split into sub-tabs**, derived from the keys by
  `ControlSlab.tables(of:)` so there is no second list to drift. A tab is a place you go and a heading is a
  label on a run of rows: `Position` twice in one scrolling list is two rows that cannot be told apart by
  looking, which a heading does not fix, so the two guides get a tab each and the rows on screen are one
  guide's. The advanced tables keep headings instead — they arrive already inside a disclosure, and a third
  level of tabs under one would be a place you go to inside a place you went. The row costs the scroller
  exactly one row pitch, because the fold's affordance is *where it cuts a row* and only a whole pitch leaves
  that where it was.
- **The scroll offset is a fold over the beats**, not a function of the final set: `offsetToReveal` is relative
  to where the strip already is, so a take that focuses right twice reveals from the offset the first one left
  — which is what the reducer does, one command at a time.
- **`PreviewMotion` is `Motion` with the sessions removed** — a `RectAnimator` per window and one per
  enabled guide's panel, and nothing else. Which spring carries a displacement follows the schema's own sentences: a
  coast after a trackpad lift is the glide spring, a size that changed is a resize, a pure translation is the
  viewport's if the viewport moved and the strip's own rearrangement if it did not. **The cursor is not here
  at all** — `PreviewModel` owns the whole of where one is, because a hand traces its own path and a
  warp arrives in a single frame, and neither is a spring. `animation.transition` is the *shape* of every
  arrival rather than its speed, and it governs every take rather than only its own: `snap` changes every
  frame at once, and `off` holds each window at its old frame for a fixed stagger and then jumps it.
- **Save writes the file and hot reload does the rest.** No route pushes a draft to the running daemon, so the
  preview and the desktop cannot hold different opinions. The write is checked against what is on disk first,
  because a comment-only edit changes the file without changing the `Config` the loader reports.
- **Hotkeys are suspended while it is up.** `RegisterEventHotKey` claims a chord at the window server, so a
  binding fires whatever is focused — with every display scrimmed that rearranges a desktop the user cannot
  see. `HotkeyManager` holds what to restore, since the daemon's copy of the config goes stale across a reload.
- **The mock takes no input, and absorbs it.** Nothing inside it is addressable — no hover, no focus, no drag
  — but a click lands on it and stops there rather than falling through to the scrim. Those are two different
  properties and the difference is dismissal: the mock is what the user is looking at, so a click on it must
  not be a click on the blur behind it. Dismissing is Escape, or a **double** click on the blur; a single one
  is too easy to spend by accident on a window covering every display, and what it costs is an edit.
- **The composition owns itself while it is on screen**, from the scrims being ordered in to `close()`. The
  reference the shell keeps is for *talking* to the window — a second `⌘,`, a file that changed — and
  `dismiss()` is what ends one, since a release cannot. What that rules out is not a leak: AppKit owns a
  window that is ordered in, so a dropped last reference leaves every display dim with each callback into a
  `nil weak self` behind it, answering neither Escape nor a click, and the chords resumed because the shell
  was told it had gone. Beneath that, the two ways down answer even when there is nobody to ask:
  `ScrimWindow.tearDownOrphans()` takes the scrims off the screen, and it is every scrim rather than the one
  that was pressed on because they are one thing to whoever is looking at them. `close()` is one-way for the
  same reason the count is two — a quadruple click is three dismissals — and `DismissalTests` holds both the
  threshold and the answer of last resort.

---

## 8. Cross-cutting rules

- **Concurrency.** `@MainActor` pins the Runtime, core state, and all CA/overlay work; Swift 6 strict
  concurrency then _proves_ nothing mutates it off-thread. The only off-thread work is AX (serial per-app GCD
  lanes, marshaled back) and capture (its own queue). Nothing in the effect path is `async`, so nothing can
  suspend the pump.
- **One `AXClient` for the whole daemon.** The per-app lanes are only serial if the enumerator, the writer and
  the observers all queue onto the same ones. A lane is dropped for exactly one reason — the app quit, so its
  application element holds a port to a dead process. Dropping one for any lesser reason is worse than keeping
  it: work already queued runs on, and the next call mints a second queue beside it. So a failed observer
  registration releases the observer alone, which matters because the standing check retries one forever.
- **Platform floor: macOS 26.** Greenfield with no users, so take the newest floor and use the current API
  surface everywhere — `CADisplayLink` via `NSScreen.displayLink` unconditionally, modern ScreenCaptureKit
  throughout, no `@available` checks and no legacy paths. Revisit for a concrete tester need, never
  speculatively.
- **No pixels in the core's vocabulary.** `Effect.capture(win, size:)` is answered by `Event.captureReady(win)`
  — ids, never image payloads. The shell owns the image store, keyed by `WindowId`.
- **Coordinate spaces: the Y-flip happens exactly once**, at the **Cocoa** boundary
  (`Compositor/ScreenGeometry.swift`), whose only customers are the overlay and `NSScreen` enumeration. AX's
  global space **is** the core's space (top-left origin at the primary display's top-left), so `AXAccess` copies
  frames across with no arithmetic at all. The pointer plane is in the same position — `CGEvent.location` and
  `CGWarpMouseCursorPosition` both speak that space — and the comment there says so, because every _other_ seam
  in the shell flips and a boundary that doesn't is worth a line.
- **Settle tolerance is point-valued and lives in `EmiraCore`.** `EmiraMotion`'s `1e-3` is right for a
  unit-agnostic scalar solver and wrong for the strip: a spring's tail decays exponentially, so on a 900-point
  scroll the last thousandth of a point costs about as long as the first 900 and the cover outstays the motion.
  `Motion` supplies a sub-pixel position epsilon plus a velocity bound; position is the criterion, and the
  velocity bound exists only so an underdamped spring can't be called settled while streaking through target.
- **Feel is a calculation, not a taste.** For a critically-damped spring the remaining distance is
  `D(1 + ωt)e^(−ωt)`, so settle time is `u/ω` where `(1 + u)e^(−u) = ε/D`. Pick the duration, solve for
  stiffness.
- **Smoothness needs its own instrument.** `Spring` is analytic, so it lands on the correct position for any
  `dt` — a six-frame lurching scroll and a 76-frame fluid one trace the _same_ offset-vs-wall-clock curve, and
  no amount of `emira debug` polling tells them apart (worse, polling perturbs the subject). So
  **frames-per-transition** is reported permanently on cover dismissal, with the capture head stitched in by the
  daemon: `41 frames in 336 ms (122 fps); 145 ms capture head → 481 ms`.
- **Observability.** `emira debug` dumps the live `State` as JSON over the socket, `emira debug move` stages a
  desktop for a test without animating it, `emira watch` streams the public `DesktopStatus` as it changes, and
  `emira watch presentation` where every cover draws each window, frame by frame; `os_log` behind a small
  `Logging` wrapper; the daemon logs every command, key press, capture batch and transition to stderr. Note that
  a bundled app's stderr goes nowhere — reading `capture:` / `transition:` lines means running the daemon from a
  terminal.
- **Deterministic replay is a property the architecture has, not a feature that is built.** `reduce` is pure and
  `Event` is `Codable`, so a log of inbound events replays exactly; the reducer suites already exploit this by
  driving scripted event sequences. There is no on-disk event log and no trace flag.

---

## 9. Config

**TOML**, at `~/.config/emira/config.toml` (override: `EMIRA_CONFIG`).

**TOML 1.0.0 is the target, and the reader is measured against it rather than against emira's own file.** A
config a conformant parser accepts is one emira accepts; a file emira writes is one a conformant parser reads.
The measure is `toml-test`, the format's own suite: 703 of its 709 TOML 1.0.0 cases pass, and the six that do
not are malformed *UTF-8* — byte sequences no Swift `String` can hold, refused where the file is decoded
(`ConfigLoader.swift`) rather than where it is parsed.

Two decisions carry that. `TOML.swift` scans Unicode **scalars**, because that is the unit the spec's ABNF is
written in and every Swift property that looks like the right question — `isWhitespace`, `isNewline`,
`isLetter` — answers a Unicode-wide one instead. And a document is a **tree**, because a name means a value, a
subtable or an array of tables, and each table remembers whether it was declared, implied, made by a dotted
key or written inline — which is what the redefinition rules are stated in terms of.

A date-time is kept as the text it was written as, checked against the calendar and no further: nothing emira
has is one. Integers are `Int64` and floats are `Double`, so a 64-bit integer round-trips and a `1.0` rewritten
by `config set` is still a float.

The split is the one §3 states: the **values** are a pure `Config` struct in `EmiraCore` because the reducer
reads them; the **format** — grammar, schema, path — is `EmiraConfig`, and `String → Config` is pure by
construction. The shell owns only reading and watching.

**`config.example.toml` is the config surface**, generated from `ConfigSchema.document` and pinned by a golden
test. Read it rather than a list here; `make example` regenerates it, and the diff a human reads is `git diff`.
The variable it uses (`EMIRA_UPDATE_GOLDEN`) is opt-in and CI never sets it — a suite that repaired itself on
the way past would answer differently on a second run.

**The schema is a table, not a procedure.** One `Setting` per key, each carrying its spelling, its sentence, its
legal values, and a codec that moves the value between file and `Config` field. Reading is a loop over it; the
example document is a render of it; `emira config explain` prints it; the settings window **lays it out**. Four
consumers off one list, so nothing describing a setting is written down twice — and `Setting.Kind` carries the
rule that makes the fourth cheap: one case per shape of control, never per setting.

**A key two tables ask the same question with is written once.** The four spring tables are one sub-schema;
the guides' `position`, `width`, `gap` and `duration` are one generator over `GuideTable`, which is also what
a host reads a guide's table through — so `GuideSettings` switches on the style in exactly one place, and a
third guide is a table rather than a sweep. `width` is on that list because both guides mean the same thing
by it — the most of the working width this one may take — and differ only in how each concedes past it, which
is `span`'s sentence and the row's own truncation rather than the width's. What a factory handed the whole
sentence would state is nothing, so `enabled`, whose sentence is which guide it turns on, stays written per
guide.

**A value read once is still a setting, and `layout.default` is the one that says so.** Every other key here
is live: the reload re-resolves the geometry against it, and the desktop rearranges. This one is the layout a
workspace materializes in, so a reload changes what the *next* address becomes and leaves every existing one
alone — the same shape a window rule has, and for the same reason. Nothing about the schema, the document or
the editor knows the difference; what would go wrong if it did is a settings window promising a change the
desktop is right not to make.

**Setting something to its default unsets it.** An absent key already means the default, and a file that writes
it down pins it against ever changing. The fork lives on `ConfigDocument.set(_ setting:to:)` rather than at a
call site, because a `Setting` is what knows its own default and a bare key does not — and two consumers now
write settings. `setOrUnset(_ key:to:)` is the same rule for a key whose default is **not a constant**: a
per-side outer gap defaults to whatever `outer-gap` says two lines up, so what a line would be redundant with is
found by taking it out and reading again rather than by asking the key.

**A key can also be renamed, and it is one splice.** `rename(_:to:)` writes over the key's own text —
`TOMLSpan` carries where that is, alongside the value and the whole statement — so the value, the spacing and the trailing
comment stay where the author left them and the line keeps its place in the table. A `remove` and a `set` would
not: a refused second half deletes the binding, and the insert moves the line to the end of its table's run.

**An open table's names are the user's, so a caller holding a meaning has to ask which line carries it.**
Every method here finds a key by the text it was written as and leaves one it cannot find alone — which is
right for a splicer and a trap for an editor, because a `[keys]` name is a *chord* and a chord has more than
one spelling: `cmd-alt-h`, `alt-cmd-h` and `h-cmd` are one hotkey and three TOML keys. `names(under:)` answers
what the file actually says, and the surface that knows what those names mean does the matching. Keying an edit
by the canonical spelling instead is silent: the document is asked to change a line that does not exist, and
answers by doing nothing.

**Unknown keys are refused, and there is no second list of valid names.** The reader _takes_ each key the schema
knows and reports whatever is left, so "which keys are valid" _is_ the reading code. A declared-but-empty
`[layuot]` is caught too. Silence is the failure mode that matters: a window manager that ignores `colum-gap` is
one the user believes is broken.

**The four the table can't describe are still a list.** `outer-gap` (one logical value with five spellings),
`[keys]` (an open table whose names the user invents — editable in the window, but by a written editor rather
than by the fold), `[[window-rules]]` (repeating, ordered, cross-validated) and `[[display]]` (a partial
`[layout]` per display) each keep a hand-written reader
— but they are on `ConfigSchema.bespoke`, carrying a label, a sentence, a section, the documentation block, a
sample that disagrees with the default, and the reason the table cannot hold them. Every consumer that walks `settings` has to decide what to do about these, and before
the list they each decided by hand: the generated document placed three named constants, the coverage test
spelled three fragments into a string, and the settings window did nothing at all — which is how `outer-gap`
came to have no control without anyone choosing that. `after` names the key a surface is written
directly behind, and the document and the panel both read it, so the three gaps are together in both. A test pins that every stored property of `Config` is
covered by an entry, claimed by a surface on that list, or on an explicit not-a-key list, so a new field cannot
be added without a config story; `EmiraSettings` pins the second half, that a surface either builds an editor or
is named with the reason it has none (§7).

**A display may override what is resolved against its working area, and nothing else.** A `[[display]]`
block names a display by what macOS calls it (`name`, or `name-regex`) and sets any of `column-gap`,
`window-gap` and `outer-gap` there — `[layout]`'s own keys, read by `[layout]`'s own entries, so a bound and
its sentence are stated once. Blocks apply in file order over `[layout]`, later ones winning key by key, and an
outer-gap edge is a key of its own. They are resolved in exactly one place, `LayoutMetrics(config:display:…)`,
whose `display` has no default, so a caller that means `[layout]` as written says `nil` rather than forgetting.
The rule is what bounds the list: the layout kind is a workspace's (PRINCIPLES §1), the resize keys are about
the hand, and the presets — metrics, and so inside the rule — wait on what a stored rung means on a ladder of
another length. A block is **standing**, consulted every time its display is laid out, which a window rule may
not be; a gap is no fact about a window, so there is no second authority for it to disagree with. The settings
window edits and previews `[layout]` alone, and says why (`BespokeEditors.notEditable`).

**Writing goes back through `ConfigDocument`, not through serializing.** It holds the text beside its parse and
changes one value by splicing over the bytes that value occupies, so a file keeps its comments, ordering and
blank lines. It renders a `String`; the write is the caller's, which keeps the package free of I/O.

**Three rules about a file that isn't what we hoped:**

- **missing** → `Config()`, not an error. emira must run before it is configured.
- **broken on reload** → changes _nothing_, and reports `path:line: message`. Falling back to defaults would
  rearrange a whole desktop as the side effect of a typo, at the moment the user is least able to tell why.
- **broken at boot** → emira manages _nothing_. "Keep what you had" needs something to keep; at boot there is
  none, and adopting the whole desktop under defaults nobody wrote is indistinguishable from emira working. So
  the daemon prompts for both grants, raises the `!` menu-bar item, and leaves the desktop as it found it. The
  first save that parses starts the truth plane, the keyboard and the scan.

**Hot reload watches the file _and_ its directory, and the parsed value is the filter.** An atomic save is a
_directory_ event that kills any file-level watch along with the inode; an in-place rewrite is a _file_ event
the directory never sees. And because a directory watch wakes on any activity, what is reported is a change in
the **parsed `Config`**, not a change to the file.

**`config override` lays settings over the file, in memory, for this run alone** (`ConfigOverrides`). It takes exactly
what `config set` takes, through the same codecs, so it refuses in the same words; a toggle is keyed on the value
as well as the key, so two bindings on one setting each flip between their own value and the file's. The layer
sits between the file's reading and `applyEnvironment` — `reconfigure` derives the live config from
`parsedConfig`, the overrides over it, then the machine, and a reload and an override are its two callers — so an
edit to the file under an override leaves the override on top, and lifting it lands on what the file says _now_.
Nothing reaches the file: what persists is what was written down, and a restart is the file again. The verb takes
`exec`'s route through the core (`Effect.override`, the `config` plane), because the layer and the schema are not
the core's, and the daemon handles it on a hop off the pump so it reconfigures from the clean stack a reload
does. An override is chosen rather than broken, so the menu lists it, under a Reset item, instead of taking the
title the way a broken file does; that Reset calls the daemon directly, since a click is not the hand on the
keyboard and must not hide the pointer the way a command that did something does.

**Two functions the daemon owns, and both matter for correctness:**

- **`applyEnvironment`** — the values a file may not decide, all four of them capabilities rather than
  preferences. `transitionMode` is a preference answerable to the Screen
  Recording _capability_ (no grant ⇒ `off`; `snap` is out of reach exactly as `smooth` is, both being made of
  captured pixels). `hidesCursor` needs two conjuncts — the private cursor property resolves _and_ the pointer
  motion monitor installed — because the only exit from a hidden pointer is seeing the mouse move, and emira
  will not enter a state it has no exit from. `focusFollowsMouse` shares that second conjunct. `trackpadScroll`
  needs a cover to run under and a tap to listen through, and **its position in the function is load-bearing**:
  it reads the _post-clamp_ `transitionMode`, or a machine with no grant would keep a live gesture with nowhere
  for a 120 Hz scroll to happen. One clamp feeding another is why that line goes last rather than beside the
  grant check it depends on. A setting asked for and clamped away is logged once. **The
  struts are not here**: they are per display and they move under a running daemon (the Dock changes edge),
  so they ride on `Event.screensChanged` beside the frame they inset rather than through `Config`.
- **`applyShellConfig`** — the values that reach the shell rather than the reducer (`windowAnimation`,
  `coverMode`, `transitionMode`, the kept stills, the pointer rung and its monitor, the gesture tap). One
  function, called at launch and again from `reconfigure`, which a reload and an override both go through. Two call sites assigning a property each is
  where "the reducer and the shell read the same post-`applyEnvironment` value" goes quietly false. Two
  observations are gated here rather than left standing, and for one reason: each fires at its device's own
  rate for as long as it is installed, so neither the pointer's motion monitor nor the trackpad's tap is
  installed for a setting nobody turned on.

`main.swift` defines `applyShellConfig` _below_ everything it writes to, and that is a language fact rather than
a style: top-level `let`s are initialized in execution order and are **not** lazy, so a function declared above a
global it reaches compiles clean and reads zeroed memory if called early.

---

## 10. Directory map

```
emira/
├── Package.swift · Makefile · config.example.toml (generated, golden)
├── .github/workflows/{ci,release}.yml   ci: build+test on macos-26 · release: tip + v* + cask bump
├── .github/demo/                        the README's video: tapes, director (Swift), studio (Remotion) — DEMO.md
├── .agents/{README,PRINCIPLES,IMPLEMENTATION,DEMO}.md + changes/<epoch>.md
├── Resources/Info.plist                 LSUIElement=YES + a stable CFBundleIdentifier (TCC keys on it)
├── Resources/emira.icon/                layered icon; `make icon` compiles it to Assets.car
└── Sources/
    ├── EmiraMotion/     Curve · Spring (analytic, closed-form) · Animator · MotionBlur (+ Smear, its envelope)
    ├── EmiraCore/       Geometry · Ids · WorkspaceName · Command · CommandSyntax · KeyChord
    │                    Event · Effect · Config · Rules · DisplayRules · Engine
    │   ├── Guide/       GuideInput · GuideModel · NamesModel · GuideFace (what measures a word)
    │   │                GuideStyle · GuideDrawing — which guides there are, and one frame of one
    │   ├── State/       World · Monitors · Motion · RectAnimator · Pointer · Drag · TrackpadScroll
    │   │                Hoists · Peeks · Scrims · Tarp (the standing presentation-plane sets)
    │   └── Layout/      Layout (the kind) · Workspaces · Strip · Stack · Column · Presets
    │                    Cascade (the quit pile, not a layout) · Park
    │                    Neighbourhood (which display draws a window — the largest share of it)
    ├── EmiraConfig/     TOML · ConfigSchema · ConfigSyntax · ConfigExample · ConfigExplain
    │                    ConfigDocument · ConfigPath · ConfigOverrides (the layer `config override` lays)
    ├── EmiraProtocol/   Request · Reply · Wire (framing + probe) · SocketClient
    │                    DesktopStatus (what `watch` publishes: the public schema)
    ├── EmiraGuide/      GuideRenderer (the seam: a drawing · scale · palette · sources) · GuideFade
    │                    RoundedLayer · GuideTypeface (the face, and the one thing that measures it)
    │                    SmearLayer (the motion blur, hosted by the cover and by the mock)
    │                    WindowShadow (macOS's two window shadows, read by the cover and the mock)
    │                    PreviewGuideRenderer (the minimap) · NamesGuideRenderer (the row of words)
    ├── EmiraSettings/   Draft · Scene · Take · Catalog · PreviewModel · PreviewMotion (pure)
    │                    Camera (the lens + the marks) · Cue (the input badge) · GuideFrame
    │                    Projection (the one number) · Wallpaper
    │                    SettingsWindow (the scrim) · Stage · DesktopView · MockContent · CueLayer
    │                    MockMenuBar · MockIcons · MockNames
    │                    ControlSlab (+ ScrollFade) · Controls · Bespoke · PreviewClock
    │                    KeysEditor (the [keys] list + both bubbles) · ChordRecorder · Keycap
    │                    SettingsStyle · Environment
    ├── EmiraShell/      Runtime · Executor · WindowRegistry · WorldWatcher · Teardown
    │                    ProcessLauncher · Scheduler · Permissions · Logging
    │                    FocusSink (where the keyboard rests while emira focuses nothing)
    │   ├── AX/          AXAccess · AXClient · AXEnumerator · AXWriter · AXExecutor
    │   │                Observation · AXObservers · FocusIntent · FrameWrites · EnhancedUI
    │   │                PinFence (is the pin on top yet — the teleport's second fence)
    │   │                WindowNumber (narrows the identity join — PRINCIPLES §2's second exception)
    │   ├── Capture/     CaptureService · SurfaceCache · SCKCapturer
    │   │                WindowCard (what a window kept out of capture is drawn as)
    │   │                DesktopCapturer (one display with every window taken out of it)
    │   │                CornerSurvey (the radius of each window no cover has filmed at rest)
    │   ├── Compositor/  ScreenGeometry (THE Y-flip) · Overlay · Reconstruction (one per display)
    │   │                Compositor (the plane: one frame, and the layer route) · CompositingExecutor
    │   │                HoistPanel(s) · StackProbe (what is over this window — hoists and pins)
    │   │                PeekPanel(s) (a column another display would draw, drawn on its own)
    │   │                Scrim(s) (the see-through unfocused windows — one surface per display)
    │   │                TarpWindow (the parking lot drawn over — one strip, on the lot's display)
    │   ├── Guide/       GuideSubject (State → GuideInput) · Guide · GuidePanel · GuideIcons
    │   │                GuideNames
    │   ├── Pointer/     CursorConnection · PointerExecutor · PointerFocus · PointerWake · PointerSamples
    │   ├── Display/     FrameClock · DisplayLinkDriver · HoldTimer · ScreenWatcher
    │   ├── Input/       Hotkeys (policy) · CarbonHotkeys · FunctionKeyTap · Gestures (policy) · GestureTap
    │   ├── Config/      ConfigLoader · ConfigFile
    │   ├── Ipc/         SocketServer · RequestRouter
    │   │                DesktopSubject (State → DesktopStatus) · DesktopPublisher (the diff, on every drain)
    │   ├── MenuBar/     StatusItem — StatusModel (pure) + LoginItem + MenuBarItem
    │   └── Onboarding/  Onboarding (policy) · OnboardingWindow · PulseButton
    │                    WordmarkScene (pure — `.github/logo/scene.ts` ported, held to it by a golden)
    │                    Wordmark (draws the scene a layer per window, every display refresh)
    ├── emira-daemon/main.swift   accessory NSApplication; the wiring. Also answers `--probe-capture`
    └── emira/           main.swift (argv → Command → socket) · ConfigCommand.swift (straight to file)
```

Two spellings that recur and are worth recognising: `X` / `XSyntax` separates a value from its surface
spelling (`Command`/`CommandSyntax`, `Config`/`ConfigSyntax`), and every framework-touching subsystem is a pure
_model_ plus an AppKit _panel_ (`GuideModel`/`PreviewGuideRenderer`, `StatusModel`/`MenuBarItem`,
`OnboardingModel`/`OnboardingWindow`), so the interesting half is testable with no window server.

---

## 11. Testing

`make test` — **not** bare `swift test`. On a CommandLineTools-only machine SwiftPM doesn't wire Swift Testing's
macro plugin into the explicit-module test build; the Makefile detects that and adds the flags (and filters
SwiftPM's own bogus linker search-path warnings). Under a full Xcode the flags stay empty.

The architecture exists to make testing cheap, so the pyramid is weighted at the bottom:

- **`EmiraMotionTests`** — `SpringTests`, `AnimatorTests`, `EasingTests`: feed synthetic `dt`, assert
  convergence, no overshoot past tolerance, and that `retarget()` preserves velocity.
- **`EmiraCoreTests` / layout** — `StripTests` (scroll math, visibility, detents), `StackTests` (the
  cascade's arithmetic and its two floors), `PresetTests`, `ColumnTests` (height water-fill and its bounds),
  `ParkTests`, `DesktopParkingTests`, `LayoutTests`, `WorkspaceTests`, `MonitorTests`, `OuterGapTests`,
  `CascadeTests`, `GeometryTests`. One suite per question. Pure, fast, exhaustive. `LayoutTests` sweeps the
  total geometry queries over **both kinds**, which is what says the type answers for every window and for
  an empty workspace whichever arrangement it is in.

  `MonitorTests`, `MonitorCommandTests`, `DesktopParkingTests`, `PeekTests` and the reducer's
  `MonitorSessionTests` earn their place the way `WorkspaceTests` does: everything they assert — an address
  orphaned by a departure, the assignments a lid close and a replug have to survive, a cover that stays on its
  own screen, a window held back while *its* display is mid-capture, a `MonitorRef` with more than one answer,
  a `next` that steps over another screen's addresses, a parked body landing on the screen next door, a column
  the neighbour would draw, a window dropped on another display — is a **silent** failure while there is one
  display, so this is the only place any of it can be proved at all. `MultiDisplayTests` is the shell's half:
  the scrim's walk, a peek read as its column, and a write that crosses displays.
- **`EmiraCoreTests` / the reducer** — `EngineArrivalTests`, `EngineFocusTests`, `EngineWindowOpTests`,
  `EngineTransitionTests`, `EngineResizeTests`, `EngineHandResizeTests`, `EngineFullscreenTests`,
  `EngineRefusalTests`,
  `EngineStructuralEditTests`, `EnginePointerTests`, `EngineWarpTests`, `EngineConfigReplayTests`,
  `MonitorSessionTests`, `GuideRingTests`, `SystemFocusEventTests`, `TransitionModeTests`,
  `WorkspaceCommandTests`, `RulesTests`, `LayoutKindTests`,
  `GhostWindowTests` — all over the shared scripted world in **`EngineFix`**. `LayoutKindTests` is the seam
  the second layout hangs on: placement, focus without a cover, `move-window` swapping slots, an arrival and
  a departure resizing the whole workspace, nothing parked and nothing scrolled, the cover ordered by the
  desktop rather than the slots, a lossless round trip through `layout stack` and back, and every inert verb
  asserted to leave the state itself unchanged. A fixture there is just a way of
  saying "a desktop in this shape"; the scenarios that motivated the whole design are written as scripts:

  ```
  moveWindow(A, right); tick×3; focus(right); moveWindow(B, right); tick×N
    → assert: A's animator retargeted from its in-flight position with velocity preserved,
              B animating, exactly one transition session open, correct final targets,
              setFrame effects emitted for both, endTransition only after both axLanded.
  ```

- **`EmiraConfigTests`** — the grammar and schema (every diagnostic, by line number), the document model
  (round-trip identity over a corpus), and the schema as text (every entry reads back whatever it prints, and
  `config.example.toml` matches its golden).
- **`EmiraProtocolTests`** — envelope round-trips, framing, version mismatch in both directions, and
  `DesktopStatus` as text: its keys, and an absent fact spelled `null`.
- **`EmiraSettingsTests`** — the draft (an edit as text, unset-on-default, a refusal that does not land), the
  preview's geometry against `Layout`'s own, a take's arrangement at a given `t`, which spring drives which
  quantity, the wallpaper's luminance under the menu bar, that the mock hands the guides' own models a real
  input, and — for each take that
  is a *demonstration* rather than geometry — the assertion the setting turns on: that the focus ring
  transfers on the frame the cursor crosses the seam, that the three `system-events` rungs answer three
  different patterns of taken and declined, that a magnet settles flush and `free` plainly does not, that a
  detent catches on the second growth and lets the third past, that a drag's neighbours do not move and the
  last 500 ms are opposite between the two rungs, that `snap`, `smooth` and `off` are three different
  pictures, and that a guide is raised by motion and lowered by `duration`. Plus the five claims that
  are really about the schema and the vocabulary: every setting builds a control, every setting is demonstrated
  by a take or named on `Catalog.notDemonstrable`, every bespoke surface builds an editor or is named on
  `BespokeEditors.notEditable`, every **verb** builds a control, and every verb is demonstrated or named on
  `Catalog.notDemonstrableVerbs`. `KeysTests` drives the `[keys]` editor end to end — a binding added, retyped,
  retargeted and deleted as *text* — and `RecorderTests` covers the recorder's decision, which is a pure
  function of a keycode and a flag word and so needs no event. Two of its claims need the panel actually laid
  out, because neither is observable on a control built and never placed: that **every argument shape leaves
  the row its own width** and its ⊖ where every other row has one, and — off a real window and a real first
  responder — that a reorder **keeps the field under the hand**, which row identity alone does not buy and
  only a live editing session can tell apart. `BespokeTests` also drives the outer-gap editor end to end — a
  side that matches the base key it resolves against is not written down, and one set back to what the file
  already means takes its line out again. `ScrollFadeTests` covers the scroll affordance: which end fades and by how much,
  and — off a laid-out slab — that the scroller is still half a row short of a whole number of them.
  `StageTests` pins the presentation: the zoom holds the composition's centre whatever anchor point the
  backing layer carries, a corner travels its own distance from it, the stack is the stage's own bounds, and
  the gap between the monitor and the slab still answers the scrim. Plus `ImportFenceTests`, which is what makes the target's boundary a fact rather
  than an intention. No window server anywhere — a control is a view tree, and building one is free.
- **`EmiraGuideTests`** — the two claims a renderer alone can make. `CosmeticScaleTests` renders one input at
  `1` and at `k` and requires every frame, radius, stroke and path box in the tree to differ by exactly `k`,
  which is what makes a preview the same object rather than a second drawing — every guide, since a second
  renderer is a second place to write a number down. `NamesTypeTests` is where the packing meets the real
  face: that `GuideTypeface` never measures a word short of what it will set, in Kana and Hangul and an
  emoji as well as in Latin, and that a name in any script gets a cell it fits in. `GuideTileTests` drives
  `RoundedLayer` against a detached `CALayer`, and `WindowShadowTests` pins what a stand-in's shadow costs in
  room — that the smear pad holds the widest of the two, since a filter clips what it cannot fit. No window
  server: a layer tree needs none.
- **`EmiraShellTests`** — the pump (FIFO / non-re-entrancy / clock gating), the IPC seam over a real socket,
  `watch` over one (`WatchStreamTests`: the newest line to a slow reader, a hang-up told from a half-close) and
  what it publishes (`DesktopSubjectTests`, `DesktopPublisherTests`: a title is no line, a command about two),
  identity (`GhostIdentityTests`, `NativeTabTests`), the write path, the truth plane, capture (including the
  per-display covers in `MultiDisplayCaptureTests`), compositing (including the routing and the per-display
  raise fence in `CompositorTests`), the pointer plane, the read that turns a `State` into a `GuideInput`
  (`GuideSubjectTests`, which also pins that an input built by hand lands on the same layout) and what the
  guides' controller does with it (`GuideShowTests`, over a recording `GuideSurface`: which styles are drawn,
  that one with nothing to draw is taken down rather than left carrying its last frame, and that each guide is
  armed for its own `duration` and leaves over `GuideFade` while the other stays up), hotkeys —
  including that `suspend`/`resume` hands every chord
  back while the settings window is up, and **the keycode table pinned entry by entry against `kVK_*`** —
  config loading, onboarding (with `WordmarkSceneTests`, which holds the wordmark's port to
  `.github/logo/scene.ts` through the golden `bun run ship` writes), teardown. The table lives in `EmiraCore`, which may not import Carbon, so this
  suite is where it meets Apple's header, and it checks injectivity too: a transposition is invisible at every
  call site.
  Everything runs against the seams in §7 — the shell's untestable calls are one file deep at every boundary.

The reducer suites run with **`MockExecutor`**, which records effects instead of touching macOS: the entire
interrupt/retarget brain is verified with no AX, CA or SCK in sight.

**What the suite does not cover**, and what therefore needs the daemon actually running: anything about the
window server (whether a cover composed before a teleport, whether a warp posts an event, what an app does with
a size it dislikes), and anything visual — which now includes the two a cascade adds. Whether the cover is
pixel-identical at both ends of a transition over **overlapping** tiles is the fidelity claim §5 rests on and
the suite can only assert the order, not the pixels. And §5's soft failure — click the window either side of
a third and look at what is left of it — is a judgement to make by looking. Per `CLAUDE.md`: running the daemon and moving windows is never an
interruption.

---

## 12. Build & release

`make build` · `make test` · `make app` (assembles `dist/emira.app`) · `make dist` · `make install`.

- **The app _is_ the daemon** — one executable, one bundle identity, no launchd job. The focus sink is a
  second copy of that executable rather than a second one in the bundle (`FocusSink.flag`). The daemon has been an
  accessory `NSApplication` since the overlay existed (it needs a window server connection and a running app for
  `CADisplayLink`), so anything put under launchd would be this same GUI process. Launch-at-login is
  `SMAppService.mainApp`, and "Quit stops the daemon" comes free. The one thing given up is crash-respawn.
- **TCC records a grant against the code signature of what runs**, so grant stability _is_ product stability.
  Builds and releases are signed with the self-signed `emira` certificate (see the Makefile), so grants
  carry across `make install` and updates. An ad-hoc build would be re-asked every time.
- **The git tag is the only version authority.** No file in the tree carries a version number. `make app` asks
  `git describe` and stamps the answer into the bundle's _copy_ of `Info.plist`; the source file keeps `0.0.0`,
  which is what a build from a tarball honestly is. Run out of `.build` there is no bundle and `emira --version`
  says `dev`.
- **Two channels, one of them a release.** A push to `main` force-moves the `tip` tag and updates one long-lived
  **prerelease** with a stable asset name, so its download URL is a permalink. A human pushing a `v*` tag cuts
  the versioned release. Machines never decide a version. A tagged release also bumps the Homebrew cask in the
  tap; `tip` deliberately cannot have one, since its asset is clobbered in place.
- **The CLI ships inside the bundle and nothing symlinks it**, so there is exactly one copy of the wire protocol
  on the machine. Putting it on `$PATH` is the cask's `binary` stanza pointing into the bundle.
- Archives are `ditto -c -k --keepParent`, never `zip` (which mangles symlinks, xattrs and the signature).
  Builds are arm64 only — the platform floor is macOS 26 and `macos-26` runners are Apple Silicon.
