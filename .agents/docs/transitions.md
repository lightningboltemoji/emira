# Transitions

A window can't be moved at 120 Hz, so emira moves pictures of it. Anything that moves the strip on a display opens a transition there: film the windows it involves, raise a cover of their pictures over the whole display, teleport the real windows behind it, animate the pictures, and dissolve the cover once everything has settled and landed. Anything that moves nothing on screen (a focus change that doesn't scroll, a config reload, a display change) is plain AX writes, with no cover.

## The lifecycle

- A display's transition goes `capturing → raising → covered`, and only `covered` lets a real window move. The teleport rides only in the batch answering `coverOnScreen`.
- **The raise is fenced on the glass.** `beginTransition` reaches the window server at once, but the display composes on its own schedule and a fast app would move in the open. `coverOnScreen` waits for a frame shown since the raise and for the window server to report the overlay's alpha as published (`Overlay.confirmPublished`, off the main thread).
- **A raise is only an alpha flip.** The overlay is ordered in once and brought to the front only while the cover is down: the window server holds an ordering call for any window-close animation in flight.
- **A cover is one display's**, and so is its session: a shared one would make a scroll on one screen join the other's cover, and a hung app under one hold the other up for the whole timeout. A window may move only once the cover is up on every display it is visible on before or after the move. A window hanging past its display's edge is covered on the display its workspace is on; its far half stays frozen in the neighbour's base. A capture or a landing is a fact about a window and settles every cover waiting on it; per-frame layer calls route by layer.
- **A cover comes down when its animators have settled and every window it scoped has landed.** The wait is bounded by `[animation] hold-timeout` (1 s): a frozen cover is worse than a visibly hung app. A hand on the trackpad holds its cover open and arms no deadline.
- **A scope grows and never shrinks.** It holds every window the viewport sweeps between start and end, plus a column either side, since a retarget's new pictures take a capture round trip. A retarget widens it and extends the raised cover. The raise waits for every picture, but an extension waits per window, or a stream of interruptions would starve it.
- **Every `capture` is acked exactly once**, and the store is written before the acks: nothing rescues a dropped ack (the deadline starts at the raise), and the last ack re-enters the pump and raises the cover.
- A cover's layers stack in layout order on a strip, where nothing overlaps, and in the desktop's own order (`State.stackingOrder`) on a `stack` workspace, read and never asserted. A window being moved past another is raised over it explicitly.
- A window carried to another display is one difference in global coordinates, seeded once and drawn by both covers.
- An event that would snap arriving mid-transition (a window opening during a scroll) redirects the open session rather than writing around it.
- **Every exit owes a placement:**

| Event | Response |
| --- | --- |
| `holdTimeout` | close, dismiss, place again |
| `coverUnavailable` (no base) | abandon before anything moved, and snap |
| `axFailed` | mark the frame unverified and count the window landed |
| `screensChanged` that changes something | close every cover on every display, and place again |

- `axFailed` is a refused write, or an accepted one whose read-back didn't answer. It schedules no retry, so a hung app costs one extra write per real event. A write given up on can still land when the app recovers, and then reads as the app moving its window.

## Styles

- **Each kind of trip has a style, and trips compose on one cover.** `[animation.workspace] style` governs a switch, a display's shown workspace changing: `slide` (workspaces a screen apart), `pinch` (the strip shrinks and the two workspaces fade, the arriving one drawn over the leaving one) or `snap`. `[animation.drawer] style` governs anything crossing a drawer's edge: opening, closing, and a window going into or out of one. `[animation.window] style` governs the rest: scrolls, rearranges, resizes, size corrections, a window carried onto another workspace or display, and the viewport's aim inside a switch. So a snapped switch to an off-screen window shows the workspace at once and then slides the strip to it.
- A style is a whole look, so no pair of settings describes one that means nothing. `Config.animates(_:)` and `pinches(_:)` resolve a `Trip`, and the settings preview asks the same questions. `snap` keeps the cover with no animators, so its first frame is the finished strip. Something that rides a trip rather than drives it, the minimap's focus ring, takes that trip's style.
- **One spring (`[animation.spring]`) for every motion.** A switch's slide and its viewport aim, a carried window's displacement and a drawer's trips mix on one cover, and only a shared spring adds them up to one clean motion. The trackpad's glide is the exception, since its `1/ω` is the throw.
- `[animation] snap-all` resolves every style to `snap` and keeps the cover; `cover = "off"` raises none, so nothing animates and windows move in the open. One cover holds every motion on a display, so "no cover" can't be any one trip's.
- **Without Screen Recording there are no pictures, so the cover is `off`.** There's no placeholder anywhere: a coloured rectangle sliding where a window should be is worse than no animation.
- **The dissolve is priced per cover**: 220 ms if anything was put in motion on that display since the last cover came down, 40 ms if the cover rose onto the finished desktop. The flag is the viewport's rather than the session's, since an edit seeds its displacements before the session it rides opens. Any length is safe, because a cover only comes off a desktop that already matches it.
- `[animation] cover` also decides when a window has its picture: `exact` films for every transition; `immediate` raises over the kept photograph when its size still fits and refreshes it under the cover; `immediate-fresh` also refilms kept photographs at rest, one at a time into an idle window server, and not while nobody is at the machine.
- When a cover comes down, the core names what that display's next cover most likely needs (`keepStills`) and the store films only what no longer fits, so most transitions film nothing.
- **`slide-pinch` pulls the strip back while it travels**: every aim `driveTransition` makes pinches as deep as its travel, up to a screen's width (`[animation.window.pinch] depth`), and pops it on arrival, so a rearrange or resize that doesn't scroll stays flat. It's the switch's pinch without the dissolve, its timeline scaled by the spring's period so it settles inside the scroll and never holds a cover longer. The trackpad never pinches, since a strip scaling under the fingers would no longer follow them; a hand landing mid-pinch lets it go back to full size.
- **Two pinches on one cover:** a switch's pinch wins, carrying a running scroll pinch on and keeping its own while a scroll inside it runs. A switch that doesn't pinch ends a running dissolve, so its workspaces are drawn where they stand.
- A pinch scales everything the cover draws, a drawer closing inside a pinching switch included. A live window held clear of the cover (an open drawer, a pin) isn't drawn by it and doesn't scale.
- A pinch shows the strip it pulls in past the display's edges, the scope's column either side, rather than cutting the pictures at the strip's scaled bounds.
- `[animation] fill` (`stretch` or `crop`) is how a picture fills a rect it no longer fits, which shows during a resize, and for the whole of one that snaps. It's every picture's, since one picture can be under several trips.
- A second workspace switch pressed while the cover is up aims at a workspace nothing has filmed, so a band of desktop shows at the edge for the capture round trip. That's accepted: closing it would mean filming the neighbouring workspaces on every switch.

## Pictures

- **Nothing here is CPU-bound.** The hot path is AX messaging, bound to each app's main thread, and the GPU compositor, so smoothness work goes into scope and sequencing, never micro-optimisation.
- **A screenshot costs per call, not per pixel, and the window server takes one at a time.** A transition's head cost grows with the windows it scopes, so narrowing scope beats making a capture cheaper. Captures are taken one after another, the ones the cover waits on first.
- **The cover must be pixel-identical to the desktop it replaces** (backing scale, colour space, shadows), or the raise and the dissolve pop.
- **The cover is the whole display**, not the working area, because a window's shadow reaches past the menu bar's edge. The menu bar, the Dock and anything else above `Overlay.level` composite over it, so its base leaves them out rather than doubling them. The base also leaves out closing windows, nubs the tarp hides, and every window filmed in the same turn.
- A picture is its window and what's attached inside its frame, never the window it's attached to; one that comes back the wrong size is taken again without the children.
- **A window its app keeps out of capture** (`sharingType = .none`: password managers, MFA prompts) films clear, so it's drawn as a card: its frame, its app's icon and title, "Hidden from screen capture".
- One photograph per window, matched on size alone; a display change drops them all. A cover holds its photographs at full resolution while it's up; released, each is reduced to quarter scale off the main thread, which is both the memory budget and what keeps an old picture from passing for the window now. A picture with a hole in it (an app that paints only what's on screen) loses to a whole one of the same size while that one is recent.
- Each window's corner radius is measured off its pictures and outlives them; veils and the pin cut use it. A window the window server is animating open is drawn at its final size inside a clear border while its frame lags, so only a reading taken at rest is final.
- **Stand-ins cast macOS's two shadows** (`WindowShadow`): the key window's (σ 20, dropped 17.5 pt) and every other window's (σ 8, 6.5 pt), by the focus the pictures were filmed under.
- **A fast frame is smeared, not strobed.** A stand-in that moved far since the last frame is blurred along its step, `[animation] motion-blur` of it, like a film shutter; the blur builds over `motion-blur-attack` and clears at once, and comes off entirely at rest so the dissolve is exact. It's the shell's alone (`SmearLayer`), and the settings window's mock uses the same object.

## Pins under a cover

- A pin is the one live window on a covered display: the cover is cut to its silhouette, rounded by its measured radius, and held clear through the dissolve. The cut costs an offscreen composite of the whole cover, so it's made only while a pin is on that display.
- A window whose current frame overlaps the pin would draw over it once the reals move, and only focus reorders windows across apps. An opening drawer is fenced the same way, banded on its rectangle. So when a scoped window overlaps a pin or is about to, the pin's app is activated first (`confirmFocus`, answered by `PinFence` from the window server and bounded by half the hold timeout), the teleport waits for it, and the focus the command asked for is paid afterwards (`State.owedFocus`, which every exit owes).

## The surfaces

- One overlay, reconstruction, guide panel and capturer per display, and one `CATransaction` per frame across all of them, or two displays shear by a refresh.
- **A raised cover holds alpha 254/255.** At full alpha everything under it is occluded and an app may stop drawing; at any alpha that rounds to 255 the window server composites nothing beneath it, and a cover dissolves through black.
- Levels, top down: guides `.floating + 2`, hoists `+ 1`, the cover `.floating`, veils and the tarp `− 1`.
- Displays are reconciled, not fixed: the compositor, executor and capture service are wired once, and a display change swaps only the surfaces and capturers inside them. A display that changes geometry at all is rebuilt rather than updated, and the core takes every cover down first. A departed display is left out of capture and fences.
- **One frame clock, on the fastest display.** Springs are analytic in real `dt`, so a slower screen drops frames rather than a faster one being under-driven.
- Smoothness needs its own measure, since an analytic spring traces the same curve in 6 frames or 76: the daemon logs frames, fps and the capture head at every dismissal.
