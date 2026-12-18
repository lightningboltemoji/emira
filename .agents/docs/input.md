# Keys, trackpad and pointer

## Keys

- **There are no default bindings.** A registered chord is taken from every app on the machine, so binding one is the user's call. `exec` is in the vocabulary because launching a terminal is the keystroke a window manager most owes its user. It runs the line with `/bin/sh -c` in the app's own environment, not a login shell, so a Homebrew binary needs its full path (or `exec /bin/zsh -lc '…'`).
- **Hotkeys consume.** A global `NSEvent` monitor can't swallow a key, so chords go through Carbon's `RegisterEventHotKey`. Carbon has no `fn` at any width (an invented fn bit registers, then answers to the bare key), so a chord with `fn` goes to a consuming `CGEventTap` on its own thread, created only when a binding uses one. A swallowed press's release is swallowed by key, since fn is usually let go first.
- macOS sets the fn flag on the arrows, F-keys and navigation keys whether or not fn is held, so `KeyChord.parse` refuses `fn-left` and its kin.
- The keycode table lives in the core, which can't import Carbon, so `HotkeyTests` pins it against `kVK_*` entry by entry and checks no two keys share a code.
- Hotkeys are suspended while the settings window is up.

## Trackpad

- `[trackpad] scroll` is off by default: the gesture is macOS's until the user hands it over. On, three fingers drive the viewport directly, frame by frame, and the lift settles on a column edge (`magnet`) or coasts (`free`). The lift projects where a flick lands, `v/ω` ahead under `[trackpad.glide]`, whatever the style: a coast is a critically damped spring aimed there, so it decays exponentially and its settle time grows only with the log of the throw, and the glide's default is solved to keep any flick inside the 1 s hold timeout. A magnet only chooses its column by it and travels on `[animation.spring]`. The lift is a window trip, so under `[animation.window] style = "snap"` it lands at once.
- The gesture tap reads raw contacts, which never see the system's scroll direction, so the direction is a setting of its own.
- A scroll runs under a cover, so with `cover = "off"` (or no Screen Recording) trackpad scrolling is off too.

## Pointer

- The pointer composites above every window, the cover included, and no public API lets a background app hide it; `CursorConnection` is one of emira's two private symbols. Passing over the Dock brings it back whatever emira does.
- `[pointer] hide` works only while the pointer motion monitor is installed, since motion is the only way back from a hidden pointer. A hide is asserted again rather than latched: the window server drops a background app's hide on activation without saying so, and restores the cursor only after the activation call returns, so activations are reported a turn later. `CGDisplayHideCursor` counts per connection, so the core tracks whether it has hidden the pointer and never hides it twice.
- A warp posts no event, so it can't be mistaken for the user moving the pointer.
- Pointer samples never enter the pump; the shell filters them into one `pointerEntered` crossing. The motion monitor and the gesture tap are installed only while a setting needs them.
