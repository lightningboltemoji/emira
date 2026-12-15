# The truth plane

Where windows really are, read and written through the Accessibility API. `AXEnumerator` reads, `AXExecutor` writes, `AXObservers` watches, `WindowRegistry` binds identity, and `WorldWatcher` turns all of it into events. AX latency is each app's main thread, not ours: we can mask it, not fix it.

## Hygiene

- **Touch as little of an app's tree as possible.** Chromium, Electron and JVM apps start a heavyweight accessibility engine the moment a client touches their tree. Read window-level elements only, never below a window, cache elements, and don't re-read what an observer reports.
- **`kAXEnhancedUserInterface` animates and offsets `setFrame`.** It's turned off just before a write and restored after: read before written, never introduced to an app that didn't have it, never left off. A batch is one lane job per app, so it's toggled once per app.
- **Never block our own run loop.** Every call runs on a serial per-app lane, and one `AXClient` serves the whole daemon so readers, writers and observers share the lanes. The messaging timeout is set once on the system-wide element, the only place it reaches every window. A lane is dropped only when its app quits; dropping it for less leaves queued work running beside a second lane.
- **Expect clamping.** Landing exactly can take size, position, size. An app clamps to the display it last knew, about 20 ms behind a move, so a write across displays waits before its corrective pass.
- **A read that times out is the app saying nothing, never no.** `AXUnanswered` keeps it apart from every other answer; a scan with one is incomplete and retires nothing, and an unanswered read is asked again within a budget.
- **An empty `AXWindows` isn't an app with no windows.** Finder answers empty while its windows are still the app's children, so an empty answer is asked again as `AXChildren`.

## What counts as a window

- `kAXWindowsAttribute` isn't a list of windows and a subrole isn't a stable fact: AppKit derives it from `canBecomeMain`. An unrecognized role isn't a window. App chrome that happens to be an `NSWindow` is declined at the boundary: no title bar and not resizable (Zoom's toolbar popups), or `AXUnknown` with an `AXMain` that can't be set (Chrome's find bar). An `AXDialog` with a full-screen button is a main window a modal is blocking, and tiles.
- Adopting a non-window isn't free: it mints an id, attaches an observer, and wins hit tests over the window beneath.
- Only `.regular` apps are swept. An accessory app's window is admitted once the window server names its pid. An app's key is its bundle id, or its executable's path where it has none.

## Identity

- **A bind must be unique both ways within `Tolerance.identity` (2 pt), or it's no bind.** A nearest match always answers, and a wrong one is permanent and invisible. The join weighs owner, then frame, then the window's number (`WindowNumber`), which only narrows the candidates the public join found. With no answer, the window is unmanaged rather than guessed.
- **A native tab group is one window to emira.** AX lists only the selected tab; selecting a tab for the first time posts `AXWindowCreated` for a window that already existed, selecting one shown before posts only `AXMainWindowChanged`, and the tab it replaced is never destroyed. `WindowRegistry.rebind` keeps the `WindowId` across a switch, so the column, width and workspace survive with no event. A destroy waits one scan before retiring an id when a successor is possible. A re-point drops every picture held by that id.
- A tab shown for the first time is fitted onto the screen by AppKit, so the join also tries the group's rectangle slid onto each display.

## Reconciliation

- Every edge can be missed, so a heartbeat (`reconcile`, every 3 s) reads the window list and repairs five states: every app observed, every managed window observed, every report answered, every managed window still alive, every on-screen window managed. The retry chain in front of it is a hurry, not the repair.
- **It yields to the frame loop.** `CGWindowListCopyWindowInfo` first synchronizes this process's pending Core Animation commit, so during a transition it costs hundreds of milliseconds. It's skipped while `Motion.needsFrames`, and stays on the main thread, since another thread would only move the wait.
- **Absence from the window list is a death certificate; an empty list is a failed read.** Off screen is a question, answered by scanning the app. While an app has a window in native full screen, AX describes only the Space in front, so none of its windows is retired for going missing.
- **LaunchServices gives early notice.** A quitting app looks healthy to AX for hundreds of milliseconds. `activationPolicy` becoming `.prohibited` and `isHidden` (⌘H, which nothing else reports) are watched with KVO and take an app's windows off the strip at once. Whether a window can still take focus is asked of `NSRunningApplication` and the window server, never of the app.
- A window faded to alpha 0 or ordered out posts nothing, so whether it's drawn is read at each reconciliation.
- **Seen open, or met?** A window emira watched open gets the first preset and its rules; one it met mid-life keeps its size. Only an app launch or a window appearing means born; scans that merge lean to met. A window numbered above the highest number at boot that hasn't stood unmanaged for a round is born, whichever scan found it.
- **Our own writes aren't the app moving its window** (`FrameWrites`). A move reported while our write is out is dropped and the landing's frame kept; a report after the landing is the app.
- Observers speak `WorldObservation`, not `Event`. A window appearing has no number yet, a move report carries no frame, a mouse-up isn't the end of a resize, and an app placing its own window matters only where it comes to rest, so the watcher owns the clocks that wait for those answers.
