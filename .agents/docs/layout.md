# Layout

A workspace holds a `Layout`: columns of windows, a kind, and the geometry the two resolve to. Displays hold workspaces (`Monitors`); where windows really are is `World`'s.

## Two kinds

- **`strip`**, the default: an endless row of columns, scrolled into view. Windows never overlap and are never clipped to fit.
- **`stack`**: a diagonal cascade over the working area. All tiles are one size, set by how many there are, so an arrival resizes every window and nothing scrolls. Squeezed, the stagger gives way before the tiles, down to `Tolerance.identity`, since tiles closer than that can't be told apart by the identity join. Not `Cascade`, which is the pile emira leaves windows in when it quits.
- The kind is a stored field of `Layout`, set per workspace by `layout strip|stack`. `[layout] default` seeds a workspace when it's first made and never after.
- A cascade reads the columns as a flat list and never writes them, so `stack` and back finds every column and width as it was. A layout change is a structural edit and needs no machinery of its own.
- A cascade is drawn in macOS's stacking order, read and never asserted: asserting one would mean focusing every window after every edit. So which part of a buried tile shows is macOS's answer, and focusing a window fixes it.
- **A verb means the same everywhere, or nothing.** On a `stack` workspace the column and width verbs (`consume-or-expel`, `cycle-width`, `grow`, `shrink`, `cycle-height`, `center-column`), trackpad scrolling, the resize and preset settings and the two pointer dials are inert: answered `ok`, state unchanged, each pinned by a test. Focus and `move-window` walk the diagonal. Most of it is degeneration (every scroll answer is 0) rather than branching.

## Widths and heights

- **A width is a stack of shadows:** `fullscreen` over an explicit width (`grow`, `shrink`, a hand resize) over a preset rung (`cycle-width`). Nothing underneath needs restoring. Percentages are of the working area, so `grow` and `shrink` are exact inverses.
- `fullscreen` on a window with stackmates takes it into a column of its own, which is how it gets the full height too; a second press puts it back in its row, in the same column.
- **`resize-detent`** stops a `grow` or `shrink` where the strip would sit flush with a viewport edge, and the next press spends the whole step. Presets ignore it, a rung being an exact intent.
- **A proportion is a share of the span and of one gap:** `(span + gap)·p − gap`. Proportions summing to 1 fill the span exactly and `p = 1` is the whole span, so raising `column-gap` narrows proportional columns. `Extent.proportion(of:)` is the inverse, for anything that records a measured size as intent.
- Heights do the same inside a column: a hand-drawn height over a rung over auto, and the autos share what's left after the gaps. Heights are keyed by window, so they travel with it.
- **`fullscreen-when-alone`** (on by default) gives a lone window the whole strip. It's a seed, applied where a strip gains or loses a window and when a reload changes the setting, so a width verb on the lone window stands until then. A seed chooses the rung and a verb clears the shadow, whether the seed is the ladder, a rule, or the width a window had before emira started.
- **What an app refused, the geometry reads.** `World.corrections` holds one `{wanted, actual}` per window, keyed on the question so one refusal can't ratchet every other preset. It rides in `LayoutMetrics`, which every geometry query already takes, so none can forget it. `parkFloors` is the same for parking; `refusedFrames` only records that a place was asked and refused, so it isn't asked again. A resize verb forgets a window's corrections and asks again: an app's limits change with what it's showing, and nothing reports that.

## Three areas

Every geometry query picks one. They differ only while something is pinned.

- **Nominal** (the working area less outer gaps) is what a proportion is a share of. A pin doesn't enter it, so pinning re-proportions nothing.
- **Logical** (`contentArea`, less each pin's band) is where the strip lives. Widths are squeezed into it on every read and never written back, so a released pin gives the width back.
- **Physical** (`screenArea`) is what's on screen: visibility, park or place, the capture scope. Asking visibility of the logical area would park any column with an edge in the margin.

A pin's band is a strut and an outer gap isn't, though the arithmetic matches: no window ever stands in a strut, while columns cross a gap in motion, and a neighbour shows in it at rest when the outer gap is wider than the column gap.

## Parking

- **macOS won't let a window go fully off screen.** Extreme coordinates clamp to a sliver about 40 px wide; a precise position can leave as little as 1 px, depending on the app. So a parked window is a nub at a corner, its title bar left showing as a grab handle. A window that can't hide can't be throttled for hiding, so a parked window shows again without a flash.
- **One parking lot for the whole desktop** (`ParkingLot`), chosen from the arrangement: a corner with no display beyond it (one there would catch the window's body), preferring the main display, then the one furthest bottom right. Park slots are numbered in one run across it; a run per strip would give two windows one nub, which the identity join, matching on frames, couldn't tell apart.
- **A window is drawn only on the display holding most of it.** A column hanging off an edge is drawn there, cut at the edge, until most of it is past; then macOS would draw it whole on the neighbour, so it's parked and its own display shows a peek. A tie is macOS's to break, and a mirror isn't a neighbour.
- AX stores whole points (a position floors, a size rounds half down), so every frame written is rounded, and the diff and the landing share one tolerance.

## Workspaces and displays

- **36 workspaces at fixed addresses**, `1`–`9`, `0`, `a`–`z`, in the order the keys sit. A fixed set needs no creation or deletion policy. Nothing persists across a restart.
- A workspace lives on one display; a display shows exactly one, and showing claims it. A display left with nothing takes, nearest first with forward winning ties: one it holds with windows on it, then one it holds or nobody holds, then one another display holds but isn't showing.
- Which workspace is shown is the display's fact, so `Workspaces` is handed the shown addresses rather than knowing displays exist.
- An absolute workspace reference goes wherever that workspace lives; `next` and its kin stay on the acting display. A monitor reference clamps rather than wraps unless it says `-wrap`, and a direction picks the nearest display whose centre lies that way.
- Off-screen workspaces sit one screen above or below, so `1 → z` slides as far as `1 → 2`.
- **A display's workspaces outlive it.** Sleep, lock, clamshell and KVM switches pass through zero- and one-display states, so a departed display's workspaces are remembered under its id and taken back when it returns, and what was shown with nothing attached is kept too.
- **macOS names the main display, and emira follows.** It moves the role in the same reconfiguration report as the display arriving or leaving that caused it, so the two never disagree. When the main role moves while the user is on the old main, the two displays trade workspaces: docking to a monitor that becomes main moves the work there, and closing the lid afterwards changes nothing. A display merely arriving moves nothing.
- A reconfiguration may not leave focus on a workspace nobody is showing; it gets the reveal a Cmd-Tab across workspaces gets.
- `[[display]]` blocks override the gaps on one display, matched by the name macOS gives it, and nothing else. They're resolved in one place, `LayoutMetrics(config:display:)`.

## Windows off the strip

- **Window rules** match an arriving window once and seed a workspace, a float or a width; they're never consulted again. `smaller-than-focused` and `from-focused-app` compare it with the window it opened out of, and match nothing for windows adopted at launch.
- Only `AXStandardWindow` tiles; dialogs, sheets, panels and popovers float. A window emira saw open takes the first preset and its rules' workspace; one it met already open keeps its size and stays put.
- **A pinned window** is on no workspace: full height at one edge of a display, with every workspace that display shows laid out beside it. It takes its column's width, the width verbs drive it, and the quit cascade rescues it. When its display leaves, it moves to the acting display, evicting any pin already on that side.
- **A drawer's window** is on no workspace either: parked after every strip, and placed in its drawer's rectangle while the drawer is open.
- **A window in the Dock or behind ⌘H** comes back where it stood: its workspace, its row if its column survived, else beside the nearest window it stood by.
- **A window in native full screen keeps its column.** macOS animates it to its own Space and back, so nothing is covered, and meanwhile nothing places, parks or veils it.
- **A window's own resize handle works.** While a button is down, the first window to change size is the user's (our own writes report the same `AXWindowResized` an app's clamp does, so the button is the only evidence of a hand); once it stops moving after the release, its size becomes its column's width or its height, as a share of the area it was drawn against, so it carries to another display. Dragging a left edge moves the viewport by the difference to keep the edge under the pointer, and a height drag sends the neighbour on that edge back to auto. A drag that only moves a window is reverted, unless it drops the window on another display, which is `move-to-monitor`.
- **An app resizing its own window teaches nothing**: once it goes still, the window is put back where the strip wants it.
