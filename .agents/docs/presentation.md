# Hoists, peeks, veils and the tarp

With no transition running there's no cover, but four things still draw over the desktop. Each is a window of ours showing what emira may not do to a foreign window: raise it, clip it, make it transparent, hide it. The core decides each set (`State.hoists`, `peeks`, `scrims`, `tarps`) and sends the whole set every time; the shell diffs it.

## Hoists: a float that stays on top

- macOS stacks windows by last activation and `AXRaise` orders only within an app, so a click on a tiled window buries a float. A buried float is drawn back over the desktop from its own pictures, one non-activating panel per float, and a click on the picture focuses the real window.
- Never over an open drawer, nor for anything an open drawer covers: the panel would stand over the drawer.
- Only while something covers it, only for floats the user chose (a float toggle, or a rule, `role = "dialog"` included; never the dialogs macOS floats on its own), and only when emira placed the window covering it.
- A standby picture is filmed while the float is in the open, so the hoist is up the instant the float is buried; it then cross-fades to a picture filmed after the burial. Neither is live, which is hoisting's standing cost: an `SCStream` would keep the screen-recording indicator lit for as long as a float is buried.
- **Decided on focus reports, checked against the window server.** The order is reconstructed from focus reports and can be wrong (a JVM lifts a dialog over its frame; a click can raise a window and report nothing), so `StackProbe` reads the real order after each burial, click and activation, when a cover comes down, and periodically while a float is on screen, and a disagreement corrects the core. A released hoist fades only once nothing foreign is over the float, within a bound.
- One window per hoist because the window server routes clicks by window frame only; a transparent region swallows a click. A panel that can't join all Spaces stays out of full-screen apps with nothing watching Spaces.

## Peeks

- A column most of which hangs onto the next display is parked, and its own display shows the part it would hold: a borderless panel at the back of the normal level, cut to the display, painted from the column's pictures. Floats and dialogs stack over it as they would over the column, and the veils read it as the column, cut at the column's whole frame. A click on it reveals the column.
- Its picture is borrowed from the transition that put it there, then its own, then frozen; it's filmed again only when its size changes.

## Veils: unfocused windows see-through

- `[focus] unfocused-opacity` below 1 makes unfocused windows see-through from the other side: one window per display composites a photograph of the desktop over them. That is the same blend as the window being transparent, so what can go wrong is never the blend, only the backdrop.
- **The backdrop is the desktop with every window taken out.** A window is veiled only where the desktop, or another veiled window, is behind it, and where an opaque window is behind, that region is cut out of its veil. That works because strip windows don't overlap; a `stack` workspace isn't veiled. A column scrolled under a pin is the one approximate case.
- The photograph is frosted by `unfocused-blur` and shaded: it darkens a window by the desktop's lightness instead of mixing the desktop in, so a veil reads alike over dark and light windows. Both are baked in when it's filmed. It's refilmed only when the desktop is quiet, never on a focus change.
- **Every frame in the mask comes from the window server.** The core names windows and veils, never rectangles. A move reaches the window server 8–42 ms after its AX write lands and nothing announces it, so the shell reads the stacking when a set arrives and recuts until the reading stands still. A write still out keeps the watch open, and a new window is watched onto the screen from its announcement.
- **A set waits for its desktop.** A covered display takes its new set in the teleport batch; an uncovered one keeps its set while a write touching it is out and takes the new one once every write has landed.
- A veil that moved fades over `ScrimWindow.fadeDuration`; anything else is cut at once. The core says which, since only it knows why a set changed.
- The mask is a layer tree, one shape per window, so where a window is and how see-through it is change separately and a correction can land mid-fade. The window's own alpha is only a gate.
- The cover carries the same veil through the same photograph, so a transition doesn't flash unfocused windows solid. It doesn't carry the cut-outs.
- A window in the hand lifts every veil until the drag has ended and settled: a mask is cut once per set.
- A window AX has let go of stays on screen through its app's teardown, unannounced, so the mask ignores it (as a cover's base cuts it out) until the window list stops carrying its number.
- Nothing is filmed or cut while a full-screen app's Space is in front, and at `unfocused-opacity = 1` nothing is filmed at all.
- A sheet wholly inside a veiled window takes that window's veil. Shapes are rounded by each window's measured corner; a window no cover has filmed at rest is measured by `CornerSurvey`.

## The tarp

- A parked window's nub is drawn over by a patch of the desktop with nothing parked in it, with the shadows of the windows that aren't parked drawn back in and those windows cut out so they stay live.
- It covers a nub only while the window server shows that window standing in its slot, so a park still landing, or one an app refused, stays in view.
- **It holds alpha 0.999.** At full alpha the windows under it read as occluded and an app may stop drawing them, which is the flash a nub exists to prevent. It takes no clicks, so a nub is still a grab handle.
- It's cut with the veils, from the same reading, and a cover's base leaves out what it hides.
