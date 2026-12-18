# The settings window

A second way to edit the config file, not a second authority: it reads the file, writes the file and tells the daemon nothing. Hot reload does the rest, so the preview and the desktop can't disagree.

## Boundaries

- `EmiraSettings` sees the config and the geometry, never the reducer: `ImportFenceTests` fails on `Engine`, `State`, `Event`, `Effect` or `Command` in its code. A preview has nothing to place, cover or refuse, so reaching for the Engine would build a second desktop.
- The shell hands over the file's text, takes back text to write, says when the file changed underneath, and is told when the window has left the screen. Saving and closing are separate: a save leaves the window up.
- **It splices, never rewrites** (see config.md). A file that doesn't parse doesn't open the window; the menu says so and offers the file.
- A write is checked against what's on disk first, since a comment-only edit changes the file without changing the `Config`.

## The composition

- A dimmed blur over every display, at `CGShieldingWindowLevel() − 1` to cover the menu bar and Dock, with the mock monitor and the controls on the display holding the pointer. It's `.hudWindow` with `.behindWindow` blending: `.underPageBackground` and `.windowBackground` render flat black.
- **It always comes off.** Escape or a double click on the blur dismisses it, unconditionally; a single click is too easy to spend by accident on a window covering every display. While on screen the composition owns itself, and a dismissal nothing answers still takes every scrim off (`ScrimWindow.tearDownOrphans()`).
- Hotkeys are suspended while it's up, since a chord would rearrange a desktop nobody can see.
- It's set down and lifted off by one symmetric animation: the stack travels the last 4% of a zoom while everything dissolves. A scrim can't zoom, its edges being the screen's, so only the stack travels. Reduce Motion keeps the dissolve and drops the travel.

## The preview

- **The mock is the desktop's projection at a third scale**, after the cover and the guide. One scalar, `k`, is applied in `Projection.mock(_:)` and nowhere earlier, so layout runs in true points and an 8 pt gap is 8 pt of a real screen. The guides on the mock are the daemon's own renderers at `k`.
- A `Scene` is the set and a `Take` is the script over it, keyed per setting. A setting that is geometry needs no script; one about behaviour plays the commands that show it. Every setting and every verb has a take or is named in `Catalog` with the reason it can't be shown. A take answering `nil` holds the stage.
- A script says what happened and the draft decides what it did, so a value whose answer is "nothing moves" reads as a refusal rather than a broken preview.
- Motion on the mock always shows its cause: a key pressed, the pointer crossing a seam. The cue is for a cause that isn't on screen, such as a chord or a swipe, and is up only for that beat.
- **The cue names the cause as a command**, spelled as `[keys]` spells it, since a chord is one user's keyboard. `focus.system-events` shows `⌘⇥`, its subject being focus emira didn't cause.
- **Two motion vocabularies never mix**: the camera has its own fixed curve and the desktop has the draft's springs, so a sluggish spring can't hide behind a sluggish lens. A hand isn't a spring: input is tracked one to one, a warp jumps, and an animated hand follows a minimum-jerk reach.
- **Legibility comes from the camera, never from a lie.** Nothing on the mock is drawn larger than it is, and no camera draws a real point as more than one mock point (`Camera.maximumScale`), so a 40 pt gap is shown 40 points wide. Only the minimap's panel may be framed closer, since nothing there is read as a length.
- A pane is one image, drawn at true-point sizes and rasterized at the mock's scale, taken on arrival and never in flight, as the compositor treats a screenshot.
- `PreviewMotion` is `Motion` without the sessions. Its scroll pinch is the daemon's `Pinch`, scaling a strip layer that holds the tiled panes and clips them to the display, as the cover's does. The cursor isn't in it: a hand traces its own path and a warp arrives in one frame.
- A setting that fires on an event is asked on the event, never held: `pointer.follows-focus` warps when focus moves, not every frame.
- The mock is one workspace with no drawer coming or going, so the window trip's style and the cover decide how every take arrives (`PreviewLanding`): springs, cuts, or, with no cover, each window waiting on its app. `exact`'s capture holds the motion first under springs and cuts, never under `off`, which has nothing to film.

## The panel

- Rows are a fold over `ConfigSchema.settings` by section, one control per shape of value. A bespoke surface has a written editor (`outer-gap` as four edges on one row, `[keys]`) or is named in `BespokeEditors.notEditable` with the reason.
- A section is a tab when it has something to show. One whose surface spans sub-tables gets sub-tabs, derived from the keys, unless it has rows of its own, which a sub-tab would have to claim; its tables are headed instead, by their path below the section ("Window pinch", "Trackpad glide").
- A row that means something only under the rest of the draft (a pinch's, under a style that pinches) is a `shownWhen` on its `Setting`. Rows are built once and shown or hidden from each draft, heading and all, never rebuilt: the row that decides is itself a row.
- **`[keys]` is one row owning its children.** A binding is a chord capsule (set its chips, or press the chord) and a command capsule. The draft is the authority on what's legal and the editor only on what may be offered; two spellings of one chord are one hotkey, and both capsules are flagged. Rows are matched to bindings and moved in place, since taking a view out of the hierarchy ends any edit inside it.
- The panel shows there's more by cutting a row at its bottom edge and fading only the end that has more (`ScrollFade`), never with a scroll bar.
