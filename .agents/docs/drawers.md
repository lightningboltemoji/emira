# Drawers

A drawer is a name and at most one window, held off every workspace until it's summoned over the strip of the acting display. It's for an app you visit rather than work in. Opening it moves nothing on the strip, and closing it leaves the user where they were.

## Model

- **`World.drawers` is the only record** of which window a drawer holds; a window's drawer is derived from it. `setDrawer` clears a float or pin as it goes in, and `float`, `pin` and `move-to-workspace` take a window out, so the three are exclusive. A drawer's window doesn't tile and isn't a float: emira places it.
- **Any name is a drawer.** One with no window is empty, nothing survives a restart, and `[[drawer]]` only overrides settings for one name.
- **Filling:** a rule's `drawer` fills an empty drawer when a window arrives, including windows met at launch, so a restart refills every drawer whose app is running. An occupied drawer leaves the window to the rule's other fields: a second window of the app never displaces the first. `move-into-drawer` is the user naming a window, so it evicts the occupant onto the strip, as `float off` brings a window in. `move-out-of-drawer` is `float off` by name, and `toggle-in-drawer` is whichever of the two applies, so one key does both.
- **At most one is open** (`State.openDrawer`), and nothing enforces that separately: opening takes focus, and **losing focus closes a drawer** (`settleDrawer`, the first post-pass), whatever moved it: a click, Cmd-Tab, a focus verb, a workspace switch, focus on nothing. Focus stays where it went. Only a close by command, or by the window going away, hands focus back to what the drawer took it from.
- **Inside a drawer** is its window and the floats that opened out of it (`World.openers`, the window each float arrived from, followed through dialogs of dialogs). A new standard window of the drawer's app isn't inside: it tiles beside `lastTiledFocus` and the drawer closes. That includes panels AX calls standard, such as TextEdit's Open panel.
- **Focus on a closed drawer's window opens it** on the acting display: Cmd-Tab, a Dock click, the app raising itself, a window returning from the Dock or ⌘H. A window opened now that a rule sends to a drawer is followed into it, as one sent to a workspace is followed there.

## Geometry

- **The rectangle** is the working area less the drawer's padding; pins and outer gaps play no part, and the drawer stands over both. Padding past the axis gives way in proportion, keeping 100 points.
- **An app that refuses the size** is centred on the rectangle at the size it insists on, read through `World.corrections` like any refusal, so it isn't asked again until the rectangle changes.
- **A drawer's window is placed by emira**: a hand resize or an app moving its own window is put back once it goes still, and a drag dropped on another display moves the open drawer there.
- **Closed, it's parked** after every strip, in the one park run, at its drawer's size on the acting display, where it will next open, so the opening's picture already fits. An app that refuses that size at its nub is asked again at the opening.

## Motion

- **Opening and closing are transitions on the drawer's display.** The picture travels between the rectangle and the rectangle slid past the display edge nearest it (a tie rises from the bottom), as a window displacement under `[animation.drawer] style`, and its layer is elevated over everything. A window going into or out of a drawer takes the drawer's style too, while the strip making room for it takes the window style. A move between displays is one displacement in global space, drawn by both covers.
- **Opening fences the drawer's app to the front** before the teleport: the pin fence (`confirmFocus`), banded on the rectangle, in the head batch with the capture. The `.focus` is paid once the fence clears, then each float inside the drawer is raised again, since focusing a window raises it over its own dialogs.
- **A close that hands focus on holds it until the window is parked**: activating the strip's app first would cover the drawer in the open.
- **The cover matches the glass at its raise.** A window focus left the drawer for stands in front of it, so the drawer leaves under that window; a pin it covers is filmed and drawn under it rather than cut through it; and every window veiled before or after is filmed too, since the base is filmed without emira's own windows, veils included.
- An open drawer is held clear of any other cover on its display, as a pin is, so the strip can move under it live.

## While open

- The strip's verbs do nothing on a drawer's window; commands about a workspace act on the display's shown one. A drawer is on no workspace, so `focus-workspace` naming the one under it closes the drawer and focuses that strip, not what the drawer took focus from.
- `[focus] follows-pointer` is suspended on the drawer's display, and works across displays as usual.
- No float on the drawer's display is hoisted while the drawer is open or still leaving: hoist panels sit above the cover and the drawer both. A drawer's own window never counts as burying a float.
- `[drawers] backdrop-opacity` veils the windows under an open drawer at the stronger of it and `unfocused-opacity`. The drawer's window and its floats are holes in the mask, since anything in front of a veiled window is cut out of its veil. There's no backdrop blur: the veil photograph is one per display, at one radius.
- The empty drawer is the one refusal the socket replies with (`Engine.refusal`), so a script can fall back to launching the app.
