# emira — a scrollable-tiling window manager for macOS

A **Swift**-based scrollable-tiling window manager for macOS, inspired by
**[niri](https://github.com/niri-wm/niri)**. This document is the _what_ and the _why_: the model, the
charter, the graphics thesis, and what emira owes the person using it. `IMPLEMENTATION.md` is the _how_
— boundaries, loops, invariants.

**The keep/cut test for this file: would changing it change what emira _is_?** Mechanism belongs next door.
The investigation, the rejected alternative and the number that settled an argument belong to `changes/`.

---

## 1. The model

- **A workspace is a surface, and a surface has a layout.** There are two of them, and `strip` is the
  default and the identity of the project. Which one a workspace is in is a property of the workspace,
  changed by a verb — never of the display, which owns many workspaces while showing one.
- **`strip` is an infinite horizontal ribbon of columns.** Windows live in columns arranged left to right;
  you scroll the ribbon to bring columns into view. Columns stack windows vertically, and cycle through
  preset widths and heights. **Windows never overlap, and are never clipped to fit.** That belongs here,
  under this layout, rather than one rung up: it was never a claim about emira, only a property of the one
  arrangement there was, true in the accidental sense that nothing existed to contradict it.
- **`stack` is a diagonal cascade over the working area.** Every tile is the same size, and that size is a
  function of how many tiles there are — so nothing on it resizes, nothing on it scrolls, and an arrival
  moves every window on the workspace. It keeps the second half of the strip's promise and gives up the
  first: a cascade overlaps, and still never clips.
- **36 workspaces at fixed addresses** — `1`–`9`, then `0`, then `a`–`z`, the order the keys sit in — each its
  own surface, one shown per display and the rest parked. A fixed address space rather than a GNOME-style
  dynamic one: no creation policy, no deletion policy, nothing to collapse, which is strictly less machinery.
  Nobody counts workspaces from zero on a keyboard-driven window manager; they press the key at the left end
  of the number row, so `1` is the launch address and `0` is the tenth.
- **A window's workspace is _derived_ from the layout holding it.** There is one authority on where a window
  is, and nothing may hold a second opinion about it — which is also what settles where the kind lives: the
  workspace is the thing that holds the windows, so the layout is a property of it.
- **A pinned window is on no layout, and therefore on no workspace.** It is held at an edge of a display,
  and every workspace that display shows is laid out beside it rather than under it. The tiled *area*
  shrinks by the band; what a width **means** does not, so pinning moves the arrangement and re-proportions
  nothing. A column wider than what is left is **squeezed** into it, since one hanging past the screen
  whichever way the strip scrolls is clipped to fit, and the strip promises that never happens. The squeeze
  is the pin's and not the column's: it is never written down, so letting the pin go gives the width back.

**The order of the two goods.** If placement isn't instant and correct, we've failed. If we can _also_ make
the signature scroll feel smooth, we've won. Everything in §3 is the second win, and none of it may become
load-bearing for the first.

---

## 2. The charter: SIP stays on

**emira keeps System Integrity Protection fully enabled and uses no private system API where load-bearing.**

> **Terminology, stated once so we never flip it again:** SIP _enabled_ ("on") is the default, protected
> state, and it is the state we require. Disabling SIP is what yabai-style SkyLight injection needs.

Why this is load-bearing rather than a preference:

- **Adoption and trust.** Requiring a SIP disable is a hard sell and a security downgrade. Staying SIP-on
  means "download and run", survives OS updates, and never bricks on a macOS security change.
- **It sets the ceiling on what is possible, and we accept that ceiling.** We **cannot** transform another
  app's live surface, set its alpha or window level, hide its window, or drive Spaces privately. Everything
  that follows is designed to deliver the feel we want _within_ those limits rather than fighting them.

**The whole toolbox:** the public Accessibility API, our own AppKit windows, ScreenCaptureKit, and Core
Animation plus the display link on layers we own.

**Two private symbols, on stated terms.** Each answers a question no public route can, and each is admitted
only because it passes four tests, which any future exception is held to as well: it does not touch SIP;
failing it costs no correctness, because it decides nothing about where a window goes or only narrows a choice
the public API has already made, so that without it emira declines rather than guesses; it is reached by name
at runtime, so a removed symbol is a `nil` rather than a binary that won't launch; and it lives in one file
that a single commit could delete.

- **The cursor** (`CursorConnection`): no public route lets a background app hide the pointer at all.
- **A window's number** (`WindowNumber`, `_AXUIElementGetWindow`): the two public lists a window is described
  by share only its frame, so an app's second window on that same rectangle leaves the identity join unable
  to say which entry is which. The number only narrows what the public join found: it says which tied entry
  is the window, and refuses a lone one that isn't. It asks a trust the cursor never did: that an answer, when
  one comes, is right, since a wrong number among tied candidates is a mis-bind. A wrong number against a lone
  candidate costs only an unmanaged window. The symbol has answered unchanged on every macOS emira supports,
  and other window managers rest their whole notion of identity on it.

---

## 3. The thesis: two planes

The single most important idea in the project. A window "moving" is two independent things:

| Plane            | Mechanism                                                   | Speed                                       | Owns                                     |
| ---------------- | ----------------------------------------------------------- | ------------------------------------------- | ---------------------------------------- |
| **Truth**        | the Accessibility API                                       | slow, bound to the target app's main thread | where a window really is                 |
| **Presentation** | a layered reconstruction of the desktop, in overlays we own | instant, on the GPU compositor              | what the user sees during a transition — and, standing, where a float appears in the stack and how solid an unfocused window looks |

**Rearrange instantly on the truth plane; smooth it over on the presentation plane when a transition warrants
it.** This is the inverse of the SIP-off design — there you would transform live foreign surfaces; here we
rebuild the desktop out of pieces we own and puppet those.

The reconstruction is **layered, not flat**: a captured base holding the wallpaper and every window that isn't
moving — but nothing that composites above the cover, which draws over it live — with one captured still per
moving window on top. A flat cover cannot move in parts,
because it is one photograph. Gappy per-window overlays expose the real windows, which we are not allowed to
hide. A full, opaque, layered cover has neither flaw — it covers everything _and_ moves in parts.

Four consequences, and they are the whole design:

- **The cover is made of real pixels, never placeholders.** A coloured rectangle sliding where a window should
  be is worse than no animation at all, which is why there is no placeholder fallback anywhere in emira. Real
  pixels at a position nobody derived are the same lie in a better disguise, so a stand-in the core cannot
  place leaves the screen rather than standing where it was last put.
- **Behind a cover, teleporting is free** — no per-window flight problem, no ordering dance. But "hides
  everything" is a claim about the _display_, not about our own call stack, so nothing may move until the
  display itself says the cover is up. A cover is one display's, so the claim is quantified with it: a
  window may move only once the cover is up on every display it is visible on before or after the move.
- **Covering and animating are separate goods.** The cover answers the AX API's _unreliability_; the springs
  answer its _feel_. A user can want the first without the second, which is why the ladder is `off`, `snap`,
  `smooth`: `snap` buys atomicity — the strip is never seen half-arranged — while animating nothing.
- **The cost-floor asymmetry.** A pure **move** needs no new pixels and is fully maskable. A **resize**
  requires the app to re-lay-out and redraw, and **only the owning app can produce those pixels.** No trick
  removes that floor. All we choose is what to show while they are missing — a stretched still or a cropped
  one — and both are honest about the same absence; they differ over which lie they refuse to tell.

**The plane's standing work is drawing what we are not allowed to change.** A float macOS has buried, an
unfocused window we are not permitted to make transparent and a column macOS would draw on the wrong screen are
the same problem, answered the same way: put the pixels in a window of our own. Transparency is the sharper
case, because it is not a stand-in at all. Compositing what is _behind_ a window over the top of it is the
identical blend to that window being transparent — the same arithmetic, arrived at from the other side — so the
blend is never approximated and the presentation plane's usual trade, a frozen still for smooth motion, is not
being made. What such a thing can get wrong is never the blend; it is only ever the backdrop, and **the desktop
is the true backdrop where the desktop is what lies behind — or where what lies behind is another window the
desktop is standing behind too.** That is a second thing the strip's promise buys: windows that never overlap
are windows one photograph of the desktop can stand behind, every one of them. The second clause is for the one
overlap tiling does produce, a column scrolled under a pin, and it is the only place a backdrop is approximate
rather than exact — a see-through window's own content is lost from behind the one in front of it, which is the
quieter of the two errors on offer, the other being to stop the veil dead at the overlap's edge. A cascade is
backed by itself and takes no veil at all: its tiles are one size, so the overlaps are the whole of what says
which is on top. What does decline declines _where_ it must, because the claim is about a region and so is the
answer to it.

**The photograph departs from a pane of glass twice, and both are choices rather than slips.** `[focus]
unfocused-blur` blurs it before anything is drawn through it, which is the material macOS builds its own chrome
out of and what a detailed wallpaper needs if the window standing on it is to be read at all. And it is
_shaded_: glass adds the desktop at one strength to every window, which the eye reads as several times louder
over a dark window than a light one, so part of the veil darkens the window by the desktop's lightness rather
than mixing the desktop in. A white window is veiled exactly as glass would veil it; a darker one shows the
desktop in proportion to its own lightness. Both live in the photograph, so what composites it is still the
window server's own blend, and the backdrop is still the only thing that can be wrong.

**The residual cost is content, never motion.** A snapshot layer's _content_ is frozen for a transition's
length; its movement is always smooth. Keep transitions short.

**The reconstruction is drawn at three scales, and there is one of it.** The cover is the desktop at full size;
the guide is the same projection small enough to answer *where am I*; the settings window's mock desktop is it
smaller again, on a scrim over the real one — with the guide drawn on it by the very object the daemon hosts,
one scalar smaller again. Each is the strip's own geometry through one scalar, so an
off-screen column, an animated resize and a gap the user is dragging appear in all three without any of them
being implemented twice — and a preview that reimplemented gap arithmetic would be a second opinion about where
a window goes. What the third one does **not** get is the reducer: a preview has no truth plane, nothing to
place, nothing to cover and nothing that can refuse, so reaching for the Engine there would not be reuse but a
second desktop.

**The strip _is_ off-screen stashing.** Windows live at absolute positions on an infinite axis; a
viewport-worth is on screen and everything else is parked off it, and workspaces are further-off regions of
that same space. This is how emira **never touches native macOS Spaces**, whose animations we could not
control. Scroll is one number with every frame derived from it, which is also the handle a continuous trackpad
gesture takes: a finger-driven scroll is not a new kind of motion but this machinery with the spring replaced
by a hand — cover up, layers sliding every frame, reals teleported once. A window cannot be moved at 120 Hz,
so the reconstruction is not merely what makes direct manipulation tractable; it is the only plane it can
happen on.

---

## 4. What emira owes the user

- **Placement lands, whatever else fails.** Every degradation ends in the same geometry: no Screen Recording
  grant collapses the whole cover ladder to `off` and disables window animation, a cover that outstays
  its welcome is dismissed on a bounded timeout, and a write an app refuses is recorded as _unknown_ rather
  than assumed. Animation is a layer over correct placement and is never a precondition for it.
- **You are never focused on something you cannot see.** Cmd-Tab, a Dock click, an app raising itself or a
  display being plugged in can land focus on a parked window, and the strip reveals it under the same motion
  a `focus` command gets — not because the motion is owed, but because a strip that jumps for one kind and
  glides for the other reads as two window managers. **A reconfiguration is the sharpest case**, because the
  strip can go off screen without anything on it moving: a display that leaves hands its workspaces to a
  survivor, which holds them without showing them, so the promise is what stops a lid close ending on a
  desktop whose owner is focused on a nub in the corner. **The keyboard is held to the same promise**: macOS
  moves it only onto a window, so a verb that leaves emira focusing nothing — an empty workspace — hands it to
  a window of emira's own that swallows every key, rather than leaving it in the window just navigated away
  from. Two qualifications keep it honest: an app backfilling focus after a window closes is macOS guessing,
  not the user asking, and emira has already decided where focus goes; and _how much_ of macOS's own focus
  you still want is a dial, with focus onto windows emira doesn't place always admitted, or a modal dialog
  stops working.
- **The main display is macOS's to name, and emira follows it.** Which screen holds the menu bar is a
  setting the user already has, in Displays settings, and a second opinion about which screen is theirs is
  the same mistake as a second opinion about where a window is. So the role moving carries the workspace
  the user was on with it, and the acting display follows — a laptop docked to a monitor that becomes main
  puts the work on the monitor, and the lid then closing changes nothing, because it already moved. What
  emira does **not** read into it is a display merely arriving: a second screen is more screen, not a
  relocation, and taking the strip off the screen you are looking at is the one thing plugging something
  in must not do.
- **Where am I.** The strip is infinite and the screen is not, so the design owes an answer. A guide is it, and
  there are two of them because the question has two honest answers. The **minimap** is the strip's own extent
  drawn small, with a marker travelling to whichever end you are at rather than a fixed frame that can only
  ever show you the middle of itself; it is the cover's own projection at another scale, so an off-screen
  column, a workspace switch and an animated resize all appear in it without any of them being implemented
  twice. A cascade's own extent is one working area, so its minimap is a 1:1 miniature with the marker
  permanently full — still the answer to *what is where*, which is the half a cascade needs most. The
  **names** guide answers the same question with words instead of geometry — one per column, the
  focused one filled — for a strip you navigate by what is on it rather than by where it is. Neither may
  outgrow the screen it is answering about, and each concedes in its own vocabulary: the minimap takes a
  smaller scale, and the row of names crowds its words, then gives up the columns furthest from you once
  crowding them further would stop them being words. Each is a complete thing with a table of its own, and
  both are **off by default**, because a window manager must not put a HUD on somebody's screen they did
  not ask for.
- **The strip follows your hand, and where it stops is yours to choose.** A scrollable tiler's signature
  interaction is the strip tracking your fingers rather than a swipe firing a keystroke, so a three-finger
  scroll is direct manipulation: the offset is the reducer's own quantity and the hand writes it, frame by
  frame. What a lift then means is a setting, because both answers are legitimate — settle on a column edge,
  or coast to a stop wherever the momentum runs out — and only a scroll that can rest _anywhere_ proves the
  fingers were driving position at all. Which way a swipe carries the strip is a setting for a plainer
  reason: emira reads raw contacts rather than scroll events, so the system's own answer never reaches it and
  guessing would be worse than asking. **Off by default**, for the reason there are no default keybindings:
  the gesture belongs to macOS until the user hands it over.
- **What emira takes, it must be able to hand back.** A registered chord is confiscated from every application
  on the machine, so **there are no default keybindings** — a default would be emira taking a keystroke nobody
  offered it. That is also why `exec` is in the vocabulary: launching a terminal is the keystroke a window
  manager most owes its user.
- **Quitting hands the desktop back.** Parking is survivable only _while emira is running_; the moment it
  isn't, nothing else on the machine knows that a nub in the corner is a window. So the exit is a placement
  like any other — every managed window, on every workspace, stacked into one readable cascade, the window
  that had focus placed last and frontmost. A hung app delays a quit; it never prevents one.
- **A rule seeds a window; it never leashes one.** Window rules match an arriving window and give it a
  workspace, a float and a width — then are **never consulted again**. Every action seeds something a verb
  already owns, so the first press of anything hands the window straight back, and a rule holds no state of
  its own to go stale. A standing rule would be a second authority over a fact §1 says the strip already
  holds. Boot is where the asymmetry shows: emira sorting a desktop nobody just asked it to sort places
  quietly and assumes as little as it can — a matcher that reads a window against the one it opened out of
  has nothing a user chose to compare against, so it matches nothing — while a window opened _now_ is one
  you opened, and going there is already what a Dock click does.
- **A width is a share, and a lone window has nobody to share with.** A preset answers _how much of this do
  the others get_, so on a workspace with one window on it the question has no content and the ladder's
  first rung is simply a smaller desktop. It is the strip's rule and only the strip's: a lone tile on a
  cascade already is the whole of the area, so there is nothing for the seed to say. The first window takes the whole strip and the second puts both
  on the ladder. It is a **seed and not a mode**, which is the same promise the rules make: the width verbs
  take a lone window off it and what they choose stands, until the next arrival or departure hands the strip
  back to the rule — a width _derived_ from the strip's shape would make every one of those keys dead on the
  one window they were most needed for. **A seed chooses the rung and a verb clears the shadow**, and every
  width that is _seeded_ answers to it alike: an app's rule, a width carried over from before emira started,
  the ladder itself. There is no arrival emira treats as exempt, because a window with nothing beside it is
  the same window whichever way it got there. What it will not do is undo an arrangement somebody built, so a
  stack sharing one column keeps the width it was given rather than emira expelling a window to make its own
  rule true. On by default, because a window manager whose defaults waste the screen is one every user
  configures the same way on their first day.
- **A pinned window stays.** Some windows are not work you scroll past — a chat, a reference, something
  playing — and both answers the model already has are wrong for them: on the strip they scroll away,
  floating they go behind the first click on the work. So there is a third, and it is the one shape the
  other two are not: a window emira **places**, at an edge, that no workspace scrolls past and no cover
  hides. It is not a mode — it takes the width its column had, hands it back on release, and the width
  verbs drive it exactly as they drive a column, so the first press of anything the user already knows
  works on it. What it costs is the constraint §5 names: a window emira may not re-level can be drawn
  over by anything macOS stacks above it, and the only lever that reorders across apps is focus. So the
  pin is brought to the front before any window is moved across the space the cover leaves it, and the
  focus the user actually asked for is paid out after — which is the one place in emira where a
  keystroke's focus is deliberately late, and it is late only while something could be drawn over the
  window it is protecting.
- **A float that floats.** Taking a window off the strip is only half an answer: macOS stacks by what was focused
  last, so clicking a tiled window buries the float behind it, and nothing emira may call raises a foreign window
  across apps. A float that can be lost behind the work is not floating, it is being ignored. So a buried float is
  drawn back over the desktop out of its own pixels — or, for a window its app keeps out of capture, as a card
  saying where it is and whose — and a click on that picture brings the real window forward — the same trade §3
  makes everywhere else, a reconstruction standing where the thing we may not move should be. It is confined to
  where the truth is already hidden: a float nothing covers shows no picture, because a picture cannot be dragged,
  resized or scrolled and a float you can see is a window you should be able to use. Whether something covers it
  is the window server's to say: the focus reports the order is reconstructed from are fast and can be wrong, so
  they are checked against it. What it does have is one **ready**, built and filmed while the window is still in
  the open, because a stand-in minted at the moment of burial arrives a screenshot late and a window that visibly
  goes behind before its picture catches up has not floated at all. And it is only ever the floats the **user**
  chose, never the dialogs and tool palettes the taxonomy floats on macOS's say-so — a background app's palettes
  pinned over the window you are typing in is not a promise kept, it is a window manager in the way. Choosing can
  be done for a whole kind at once: a rule floating `role = "dialog"` says every dialog is one you want kept in
  reach, and from then on each one is.
- **A strip stays on its own screen.** A column hanging off one display's edge toward another is drawn on its
  own display, cut at the edge, however far it hangs — never on the neighbour, over that screen's work. macOS
  draws it on its own display for exactly as long as most of it is there, and past that point it would draw
  it whole on the other one, so from there the column is parked and its own display shows a **peek**: the
  part of it that screen holds, drawn out of its own pixels, veiled as the column would be. It is a picture,
  frozen while it stands, which is the right trade for a column the user is not working in and the wrong one
  for any other — so a click on it is a click on the column, which reveals it and puts the window back. On
  one display, or toward an edge with nothing beyond, there is no neighbour to take it and no peek at all.
- **A window's own resize handle still works.** A tiling window manager owns where a window goes, and the
  temptation is to read a hand on the frame as a mistake to correct. It isn't: the handle is the most direct
  thing the user can say about a size, and it says exactly what `grow` says by another route — so the size a
  drag leaves behind becomes the layout's own intent rather than something snapped away on release. It is kept
  as a share of the screen it was drawn on, so a window drawn back to the full height one display offers is
  full height on the next one too, rather than short by the difference between them. What
  cannot be honoured is honoured as far as it goes, on the same terms every other resize gets: a column is as
  wide as its windows will actually be. The asymmetry with a _move_ drag is deliberate and not an oversight —
  a size is a number the strip already holds, while dragging a window somewhere would have to mean _insert
  here_, and emira does not yet have an answer to where. **Across displays it has one**: a drop on another
  screen names the screen, which is all `move-to-monitor` ever needed, so the window goes there and travels
  from where the hand left it. And a size the window took on the way — macOS fits a window put down on a
  smaller display to that display — was carried, not drawn, so it is not kept. **An app resizing its own
  window is the opposite case and gets the opposite answer**: nobody drew that rectangle, so it teaches the layout nothing and the
  window goes back where the strip puts it — once it has stopped moving, because an app mid-animation is not
  yet saying anything.
- **A layout owes placement, and an inert verb is written down rather than discovered.** Eight verbs and
  three settings have no meaning on a cascade — everything about a column's width, a window's height, and
  which column a window belongs to — and every one of them is admitted, answered `ok`, and does *nothing*.
  Inert must mean nothing happens, never something surprising happens, so each is a guard with a test
  behind it and a row in the table `IMPLEMENTATION` §6 keeps. What is not on offer is a verb that means one
  thing here and something else there: `emira --help` is one list for the whole machine, and a vocabulary
  that changed under the user would be two window managers again.
- **No state without an exit.** emira will not enter a condition it has no way out of — it hides the pointer
  only while it can see the motion that would unhide it, rather than on a timeout that would also fire on
  somebody who is merely reading.
- **Configuring emira is editing its file, and the settings window is a second way to do that rather than a
  second authority.** It reads the file, writes the file, and tells the daemon nothing — hot reload does the
  rest, so the preview and the desktop cannot come to hold different opinions. It splices single values and
  never rewrites: emira is configured by hand today, and the comments, the ordering and the blank lines that
  group one table from the next are the author's work. A file it cannot parse does not open it at all — the
  menu says so and the file is one click away — because splicing text whose meaning is unknown is the one
  thing a GUI must not do, and a config that will not parse is the one most worth editing by hand.
- **An override departs from the file for one run; it is never a second file.** `config override` changes a
  setting in memory — the veil off while a video plays beside the notes — and the file stays the authority on
  everything that lasts: lifting it lands on what the file says now, and a restart is the file again. It is a state
  with two exits, and the menu lists what is laid, so a forgotten one cannot pass for a config that stopped
  working. The settings window edits the file and so shows the file; an override is the one way the desktop may
  differ from it, which is why the menu says so beside the window's own item.
- **A surface that covers the desktop comes off it, whatever else has failed.** The settings window dims
  every display and suspends the chords, so Escape and a double click on the dim are the whole of the way
  back to the machine, and both are unconditional. The composition is alive because it is _on screen_ rather
  than because somebody is holding it, and a dismissal that finds nothing listening takes the scrims off the
  screen itself — losing the teardown rather than the desktop. Saving is not a way out: it writes the file
  and the window stays up, so a save that read as a close would leave a dim nobody owns.
- **What the file can hold, the window can reach — or the omission is written down.** Four surfaces are
  not settings the schema can tabulate; they are still on a list (`ConfigSchema.bespoke`), and a surface
  with no editor names the reason it has none. A config the GUI silently cannot see is a config the GUI is
  lying about.
- **A config file that is wrong is an error, not a silent shrug.** Missing means defaults, because emira must
  run before it is configured. An unknown key is an error naming its line, because a window manager that
  quietly ignores `colum-gap` is one the user believes is broken. Broken on reload changes _nothing_ —
  rearranging a whole desktop as the side effect of a typo is the worst possible moment to do it. Broken at
  boot means emira manages nothing and says so, because adopting the whole desktop under defaults nobody wrote
  is indistinguishable from emira working.

---

## 5. Constraints (truths, not bugs)

- **We cannot hide, alpha, transform or re-level a foreign window.** Those need SkyLight, which needs SIP off.
  `AXRaise` is not a way around the last of them: it orders a window within its own app and says nothing
  about the app's place among the others. So both jobs fall to windows of our own — a cover that masks, and a
  picture of a float that stands where the float should be. And a third job falls to neither: a window that
  must stay **on top of the desktop we are rearranging** can only be put there by focusing it, since
  activation is the one thing that reorders across apps — which is why a pin is raised and *confirmed*
  before the reals move. This is _the_ constraint that shapes §3.
- **macOS will not let a window go fully off-screen.** Extreme coordinates clamp to a ~40 px sliver; a
  _precise_ position leaving as little as ~1 px is honoured, and how little is per app and only observable by
  asking. So a parked window is a small nub at a corner, positioned as a **grab handle** — the window's own
  title bar, where a user rescuing one by hand will throw the pointer. **Which corner is the desktop's
  question, not a display's**: the rest of the window hangs off the corner it hugs, so a screen sitting
  beyond that corner catches the body, and a window that is meant to be parked is instead sitting in view on
  another display. There is one corner with nothing beyond it, and the arrangement says which. The
  compensation is large: **a window that cannot hide cannot be throttled for being hidden**, so parked
  windows stay warm and revealing one does not flash. While emira runs the nub is not on show: the
  presentation plane draws the corner back over it as the desktop would look with nothing parked in it —
  and a hair short of opaque, since a window it occluded could be throttled after all.
- **A window is drawn on one display only: the one holding the largest share of it.** The rest of it is not
  drawn anywhere — not clipped onto the screen next door, but left out — so a window cannot straddle two
  displays, and what decides where it shows is area, not where it was put. Nothing emira may call clips a
  foreign window to a screen, so a column the neighbour would take is one emira cannot place truthfully and
  draws instead (§4). The same rule binds every window of ours, which is why each is cut to its own display.
  And an app learns which display its window is on only some time after the move, clamping it meanwhile to
  the one it left — a size written across displays is asked again once the app has caught up.
- **Only the owning app can produce resized pixels, and AX latency is its main thread's, not ours.** A busy
  Chrome or JVM window services us when it gets around to it. We can mask that; we cannot fix it.
- **The pointer composites above everything, including our cover**, and the public API will not let a
  background app hide it. The one route that works is §2's exception, and **passing over the Dock brings the
  cursor back whatever we do** — the window server enforces that deliberately, so it is a limit to document
  rather than a bug to work around.
- **Which app is active is macOS's to grant, per caller.** `NSRunningApplication.activate()` can simply be
  refused — a background agent is not always eligible to change activation — and its return value is the only
  sign. The Accessibility API is not subject to that decision, so the front stays reachable by writing
  `AXFrontmost` where AppKit is refused. Focus lands by whichever route is open, which is §4's bargain again:
  the placement is owed, the mechanism is not.
- **An app on its way out looks healthy to AX, and only to AX.** A quitting app lists its windows, names a
  focused one and answers about live elements for hundreds of milliseconds after it has given up focus — and
  the window server keeps its entry very nearly as long. LaunchServices is the register that knows: within
  milliseconds it stops calling the app activatable, and it says when the app is hidden, both long before it
  finally drops the process and none of it visible through the Accessibility API. So *can this window still
  take focus* is asked of `NSRunningApplication` and the window server, never of the app, and it is asked at
  the instant of acting rather than the instant of deciding — an app is entitled to read being brought
  forward as a reason to cancel its own shutdown. **That register is watched as well as asked.** Both facts
  are KVO-live, and nothing else carries either one: a hide has no AX notification at all, and a quit's own
  notification arrives with the dead process, far too late to close the strip over the window. Reading them
  on demand cannot stand in, since a focus report lands ahead of the answer it would need — so a departure
  is an observation like any other, and the app's death is the backstop rather than the signal.
- **A layout may _read_ the stacking order; it may never assert one.** The order is macOS's, reconstructed
  from the focus reports emira already folds (`State.stackingOrder`) and corrected from the window server's
  own reading where those reports were wrong about a float, and it is what a cover's layers and a
  cascade's guide tiles are drawn in — because a cover stacking a cascade in slot order while macOS stacks
  it in focus order is a visible cut at both ends of every transition. Asserting one is the thing a pin
  pays a focus round trip for, and nothing about a layout is worth that. What it costs is that **which band
  of a buried tile you can see is macOS's answer, not ours**: click two windows either side of a third and
  that third is reduced to two corner squares. Placement is never wrong, nothing is unreachable, and
  focusing the window repairs it — which is §4's bargain again, since the only mechanism that would prevent
  it is focusing every window in slot order after every edit.
- **A screenshot costs per call, not per pixel, and the window server serializes them.** A covered
  transition's head cost is therefore linear in how many columns it scopes and independent of display size —
  so anything that narrows the scope is worth more than anything that makes one capture cheaper.
- **Reconstruction fidelity is make-or-break.** The layered cover must be pixel-identical to the desktop it
  replaces — backing scale, colour space, synthesized shadows — or the raise and the cross-fade pop.
- **AX describes a window's presentation, not its identity or its kind.** A subrole is not a stable fact about
  a window, and `kAXWindowsAttribute` is not a list of windows. Nothing may treat what an app says about its
  own windows as a taxonomy.
- **Both system grants can change under a running daemon.** macOS re-prompts for screen capture mid-session,
  so the grant is a live value rather than one read at boot. And a **missing Accessibility grant makes AX
  return nothing, without an error** — indistinguishable from a desktop with no windows on it — so it is
  checked first and fatally: a window manager that silently manages nothing is the worst failure available.
- **Nothing here is CPU-bound.** The hot path is AX Mach IPC (bounded by the target app's main thread) and the
  GPU compositor. Latency is masked by Core Animation, never by faster arithmetic, so smoothness work goes
  into scope and sequencing and never into micro-optimisation. Swift was chosen for interop ergonomics and
  prior-art leverage, not for speed — every framework this leans on is Apple's, and the three references doing
  our exact SIP-on task are all Swift.

---

## 6. Related implementations

- **[AeroSpace](https://github.com/nikitabobko/AeroSpace)** — our closest sibling and philosophical model:
  SIP-on, public APIs only, off-screen workspace stashing, instant placement. Its window-switch **flashing**
  is precisely the artifact §3 exists to eliminate.
- **[niri](https://github.com/YaLTeR/niri)** — where the scrollable-tiling model comes from, and our north
  star for _feel_. An inspiration, not a specification.
- **[yabai](https://github.com/koekeishiya/yabai)** — the counter-example: what smooth foreign-window control
  looks like _with_ SkyLight and SIP off. Read it to understand precisely what we give up by staying SIP-on.
