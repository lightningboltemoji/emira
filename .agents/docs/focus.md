# Focus

## Policy

- **You're never focused on something you can't see.** Focus macOS moves (Cmd-Tab, a Dock click, an app raising itself, a display arriving) reveals its window with the same motion a `focus` command gets.
- `[focus] system-events` (`respect`, `on-screen`, `ignore`) decides which focus changes emira didn't cause it honours. A refusal restores the core's focus and changes no state. Our own echo and a `nil` report are always admitted. The restore goes out only while the window can still take focus, asked of LaunchServices and the window server before and after the write, so it can't undo a quit or a ⌘H.
- **Focus on nothing rests on nothing.** macOS moves the keyboard only onto a window, so when a command leaves focus on nothing (an empty workspace), the keyboard goes to the focus sink: this executable run again with `--focus-sink`, a transparent point below the normal level that swallows every key. It's a process of its own because bringing a process forward raises all its windows. Where a departure leaves focus is macOS's to answer.
- **Activation can be refused**: `activate()` returning `false` is the only sign, and a daemon launched from a terminal may be allowed to bring only that terminal forward. A refusal is answered by writing `AXFrontmost` on the app, which is also how the sink is brought forward.
- **A departure hands focus to the place it left** (`successor`): a stackmate, else the column now at that index, else the newest window still on screen on that display (`World.focusedAt` read as a stack, so closing a dialog returns to what opened it), then the strip. ⌘H passes over its own app.
- `World.lastTiledFocus` is a place, not a window: it's dropped when its window stops tiling (closed, floated, minimized, hidden, pinned) and moved to the place a departure vacated. An app focuses a new window before emira adopts it, so "where the user was working" reads this rather than live focus.
- **Focus leaving an open drawer closes it**, and focus landing on a closed drawer's window opens it.
- **A pin is a virtual column past the near end**: `focus left` at the first column lands on a left pin, and coming back never moves the strip.
- `World.focusedAt` is the stacking order too: macOS stacks by last activation, so a counter written on each focus change reconstructs it without asking the window server. A float arriving on screen is ranked without taking focus. At launch nothing has focused anything, so the scan adopts windows in the window server's own order, back to front, and that is the only stacking the core gets for the desktop it found.
- `[focus] follows-pointer` fires on pointer motion only, never window motion, and is suspended while a cover is up, or focus that scrolls would chase itself. The acting display moves with the pointer.
- `[pointer] follows-focus` warps the pointer the instant the arriving window's picture covers where the pointer will land. It has rungs that recentre as well as `lazy`, because a column is most of the screen and `lazy` would leave the pointer where it is on almost every focus change.
- Both pointer settings are inert on a `stack` workspace. The reducer drops the crossings; the shell keeps reporting them.

## Which reports to believe

- An app makes a surviving window key before it destroys the one it's closing, so the focus report usually arrives first, and the close rides the transition that report opened.
- **An app's focus report is keyboard focus only while that app is active.** A closing app still picks its next key window after the user has left it. Only the app that lost a window fills its hole; a report from anything else is focus leaving.
- **A report read off a lane is judged by the request order it left under** (`FocusIntent`): one landing after a newer focus command describes the desktop that command changed, and is dropped.
- While our own focus record stands, a real report naming its window is indistinguishable from our echo, so when the record clears the active app is asked once which window has focus.
- Focus in a sheet is focus in its window. A sheet isn't in `AXWindows`, so a report naming an unknown element becomes a read of its parent, and a report on an element not yet bound is answered when a scan binds it.
- An app can post `AXMainWindowChanged` without `AXFocusedWindowChanged` (Ghostty does, between its own windows), so a new main window from the active app is a question too.
- Silence is neither answer: `confirmAlive` asks until the app says.
