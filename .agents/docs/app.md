# The app

`emira.app` is the daemon: one executable, one bundle identity, an accessory `NSApplication` (the cover needs a window server connection and `CADisplayLink`), and no launchd job, so no respawn after a crash. Launch at login is `SMAppService.mainApp`, which records the bundle's path. The same executable answers `--probe-capture` and `--focus-sink`, and refuses any other argument rather than fall through to adopting the desktop.

## Grants

- **Both grants are needed to start; only Accessibility to keep running.** macOS can revoke Screen Recording under a running daemon, and quitting then would strand every parked window as a nub.
- A missing Accessibility grant makes AX return nothing, without an error, which looks like an empty desktop, so it's checked first and fatally.
- `AXIsProcessTrusted` answers afresh each call, but `CGPreflightScreenCaptureAccess` is cached for the life of the process, so onboarding relaunches this executable with `--probe-capture` (same signature, which is what TCC records against). A grant given to a running emira is half a grant, so onboarding ends in a restart.

## Menu bar

- One item for the whole desktop: its title is the workspace the user is on, and the other displays' workspaces go in its tooltip.
- A broken config takes the title (`!`). Overrides are listed under a Reset item, which calls the daemon directly rather than sending a command.

## Quitting

- **Quitting hands the desktop back.** A parked window is a nub nobody else knows is a window, so the exit places every managed window, pins included, in one readable cascade, with the focused window last and in front. SIGTERM and SIGINT run the same exit. A hung app delays a quit, never prevents one.
- Every event source is silenced first, by a latch on delivery, or the watcher would answer each cascade move by putting the window back on the strip.
