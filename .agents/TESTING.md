# Testing

Validate rather than guess. Where a test or a Swift snippet can't answer, run the daemon and move windows; that's never an interruption.

## Automated

| Command | What it runs |
| --- | --- |
| `make test` | every suite; not bare `swift test`, which lacks the Swift Testing flags a Command Line Tools-only machine needs |
| `make build` | the debug build, with warnings as errors |
| `make example` | regenerates `config.example.toml` from the schema, for review with `git diff` |

CI runs `make build` and `make test` on every pull request and before every release.

- **Behaviour is tested in the core.** The reducer suites in `EmiraCoreTests` drive scripted event sequences over `EngineFix`, with `MockExecutor` recording effects, so the whole transition and retarget logic runs with no AX, Core Animation or ScreenCaptureKit. A new behaviour gets a reducer test; a verb a layout leaves inert gets a test that the state doesn't change.
- **Multi-display behaviour is proved only in tests.** With one display attached every multi-display failure is silent, so the monitor, parking, peek and multi-display suites are the only place it's checked.
- The shell is tested through its seams (`WindowSource`, `WindowWriter`, `SurfaceCapturer`, `CoverSurface`, `FrameClock` and the rest); every framework call sits one file behind one.
- Goldens: `config.example.toml`, from the schema, and `Tests/EmiraShellTests/WordmarkGolden.swift`, from `.github/logo/` by `bun run ship`. `EMIRA_UPDATE_GOLDEN` is opt-in and CI never sets it, so the suite only ever checks.
- Rules the compiler can't enforce are tests: `ImportFenceTests` keeps the reducer out of `EmiraSettings` and `EmiraGuide`, and the settings suites require every setting and verb to have a control and a demonstration, or a stated reason.

## On a running desktop

The suite can't see the window server: whether a cover composed before a teleport, what an app does with a size it dislikes, whether a cover is pixel-identical at both ends of a transition, how motion feels. Those need the daemon running.

Run it in the Tart VM with the `macos-vm-testing` skill (`vmt`), never on the host: the daemon takes over every window on the machine, and synthetic input lands in the user's session.

- `tart list` and use the running VM. If none is running, ask; don't start one. Run `vmt setup <vm>` after each guest boot.
- Time things on a release build: `swift build -c release`, then `vmt push <vm> .build/release/emira-daemon .build/release/emira`, and `vmt start <vm> emira /tmp/vmt/emira-daemon`. Started that way it inherits the guest agent's grants, and its stderr (every command, key press, capture batch, and each transition's frames, fps and capture head) goes to the log `vmt log` reads. Launched as a bundled app, its stderr goes nowhere.
- Stop it with SIGTERM or SIGINT, which hand every window back. A killed daemon leaves its parked windows as nubs in a corner.
- Nothing about workspaces survives a restart. Stage a desktop with `emira debug move <window-id|bundle-id> <workspace>`, which doesn't animate, and confirm it with `emira debug`.
- Read state rather than pixels where you can: `emira debug` for the core's state, `emira watch` for what a bar sees, `emira watch presentation` for where each cover draws each window, frame by frame.
- `config override` changes a setting for one run without touching the file, which is the quick way to compare values.
- `EMIRA_TRACE=1` logs every reduce with its effects, a block per burst of activity. `EMIRA_STALL_PROBE=<ms>` logs the stack holding any main-thread stall longer than that, which a frame count can't name; `/usr/bin/sample` can't stand in, since sampling keeps the process warm enough that the stalls stop.
- The VM isn't a Mac. It shows a 120 ms fade as three or four frames and loses a motion's first frames, so pacing and short fades are judged on hardware; a window kept out of screen capture reads as wallpaper in a VM film; and colour and materials are judged on hardware too. Use the VM for behaviour and for timing one build against another, and say what still needs a look on a real Mac.
