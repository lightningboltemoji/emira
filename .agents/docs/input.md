# Keys, trackpad and pointer

## Keys

- **There are no default bindings.** A registered chord is taken from every app on the machine, so binding one is the user's call. `exec` is in the vocabulary because launching a terminal is the keystroke a window manager most owes its user.
- **Hotkeys consume.** A global `NSEvent` monitor can't swallow a key, so chords go through Carbon's `RegisterEventHotKey`. Carbon has no `fn` at any width (an invented fn bit registers, then answers to the bare key), so a chord with `fn` goes to a consuming `CGEventTap` on its own thread, created only when a binding uses one. A swallowed press's release is swallowed by key, since fn is usually let go first.
- macOS sets the fn flag on the arrows, F-keys and navigation keys whether or not fn is held, so `KeyChord.parse` refuses `fn-left` and its kin.
- The keycode table lives in the core, which can't import Carbon, so `HotkeyTests` pins it against `kVK_*` entry by entry and checks no two keys share a code.
- Hotkeys are suspended while the settings window is up.

## Trackpad

- `[mouse] trackpad-scroll` is off by default: the gesture is macOS's until the user hands it over. On, three fingers drive the viewport directly, frame by frame, and the lift settles on a column edge (`magnet`) or coasts (`free`).
- The gesture tap reads raw contacts, which never see the system's scroll direction, so the direction is a setting of its own.
- A scroll runs under a cover, so with transitions `off` (no Screen Recording) trackpad scrolling is off too.

## Pointer

- The pointer composites above every window, the cover included, and no public API lets a background app hide it; `CursorConnection` is one of emira's two private symbols. Passing over the Dock brings it back whatever emira does.
- `[mouse] hide` works only while the pointer motion monitor is installed, since motion is the only way back from a hidden pointer. A hide is asserted again rather than latched: the window server drops a background app's hide on activation without saying so.
- Pointer samples never enter the pump; the shell filters them into one `pointerEntered` crossing. The motion monitor and the gesture tap are installed only while a setting needs them.
