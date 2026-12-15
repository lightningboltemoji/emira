import AppKit
import Darwin
import Dispatch
import Foundation
import EmiraConfig
import EmiraCore
import EmiraProtocol
import EmiraShell

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("[\(stamp)] emira-daemon: \(message)\n".utf8))
}

func summary(of reply: Reply) -> String {
    switch reply.outcome {
    case .ok:                 return "ok"
    case .failed(let error):  return "failed (\(error.code.rawValue))"
    case .state(let json):    return "state (\(json.utf8.count) bytes)"
    case .desktop(let json):  return "desktop (\(json.utf8.count) bytes)"
    case .presentation(let json): return "presentation (\(json.utf8.count) bytes)"
    }
}

switch Array(CommandLine.arguments.dropFirst()) {
case []:
    break
case [Permissions.captureProbeFlag]:
    exit(Permissions.screenRecording.isGranted ? 0 : 1)
case [FocusSink.flag]:
    FocusSink.run()
case let unexpected:
    FileHandle.standardError.write(Data(
        ("emira-daemon: unexpected \(unexpected.joined(separator: " ")) — the arguments are "
            + "\(Permissions.captureProbeFlag) and \(FocusSink.flag)\n").utf8))
    exit(2)
}

signal(SIGPIPE, SIG_IGN)

if let raw = ProcessInfo.processInfo.environment["EMIRA_STALL_PROBE"], let ms = Double(raw), ms > 0 {
    StallProbe.install(threshold: ms / 1000)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor func die(_ message: String) -> Never {
    log(message)
    if LoginItem.isBundled {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "emira can't start"
        alert.informativeText = message
        alert.addButton(withTitle: "Quit")
        app.activate()
        alert.runModal()
    }
    exit(1)
}

let loader = ConfigLoader(path: Config.defaultPath(),
                          watcher: ConfigWatcher(watching: Config.defaultPath()),
                          scheduler: DispatchScheduler())

/// The file's last reading that parsed, before the overrides and `applyEnvironment`.
var parsedConfig: Config
var bootConfigError: String?
switch loader.load() {
case .success(let parsed):
    parsedConfig = parsed
    log(FileManager.default.fileExists(atPath: loader.path)
        ? "config: \(loader.path)"
        : "config: \(loader.path) (not present — using defaults)")
case .failure(let error):
    parsedConfig = Config()
    bootConfigError = "\(error)"
    log("config: \(error) — not managing windows until it parses")
}

// A file that didn't parse hides whether it wants the cover, so both grants are asked for: a later
// reload can't go back for one.
let onboarding = OnboardingModel.live(
    wantsCover: bootConfigError != nil || parsedConfig.transitionMode.covers)
if !onboarding.isSatisfied {
    log("waiting for \(onboarding.missing.joined(separator: ", "))")
}

switch OnboardingWindow.gate(onboarding) {
case .granted:
    break

case .restart(let missing):
    log(missing.isEmpty
        ? "grants in place — quitting so the next launch starts with them"
        : "onboarding closed without \(missing.joined(separator: ", ")) — quitting")
    exit(0)
}

/// Read once and shared, so the cover, the guides and the strip are inset by the same numbers.
let bootDisplays = AttachedDisplays.current()
if bootDisplays.screens.isEmpty {
    die("No displays are attached — there is nothing to manage.")
}

struct DisplayParts {
    let info: MonitorInfo
    let overlay: Overlay
    let reconstruction: Reconstruction
    let capturer: SCKCapturer
    let panel: GuidePanel
    let guide: Guide
}

var parts: [MonitorId: DisplayParts] = [:]

/// Every overlay frame is measured from the flip line, so a change rebuilds them all. `nan` equals
/// nothing, which makes the first build unconditional.
var partsFlipHeight: Double = .nan

/// What `startManaging` adopts, so a config broken across a hot-plug adopts the displays there now.
var currentDisplays = bootDisplays

// One `AXClient` for the whole daemon: the per-app lanes are serial only if the enumerator, the writer
// and the observers all queue onto the same ones.

let registry = WindowRegistry()
let axClient = AXClient()

let observation = AXObservationSource(client: axClient, registry: registry)
/// Probed by installing the monitor and taking it down again. Defensive: no macOS is known to refuse it.
let observesPointerMotion = observation.observePointerMotion(true)
observation.observePointerMotion(false)
let pointer = PointerExecutor(surface: SystemCursor())

/// The same probe, as defensive, for the trackpad's tap, which the Accessibility grant covers.
let gestureTap = CGGestureTap()
let canTapGestures = gestureTap.install { _ in }
gestureTap.remove()

let focusIntent = FocusIntent(scheduler: DispatchScheduler())
let frameWrites = FrameWrites()

let surfaceCache = SurfaceCache()

let capture = CaptureService(registry: registry, capturers: [], scheduler: DispatchScheduler(),
                             cache: surfaceCache)
let compositor = Compositor(surfaces: [])

// Asked live: a display can leave a notification before `syncDisplays` hears of it.
capture.isAttached = { ScreenGeometry.attached().contains($0) }
compositor.isAttached = { ScreenGeometry.attached().contains($0) }
capture.secondsSinceInput = {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}

let screenWatcher = ScreenWatcher()

let canHidePointer = pointer.canHideCursor && observesPointerMotion

func applyEnvironment(to config: Config) -> Config {
    var config = config
    if !Permissions.screenRecording.isGranted { config.transitionMode = .off }
    if !canHidePointer { config.hidesCursor = false }
    if !observesPointerMotion { config.focusFollowsMouse = false }
    // Last: it reads the clamped transition mode.
    if !config.transitionMode.covers || !canTapGestures { config.trackpadScroll = .off }
    return config
}

var config = applyEnvironment(to: parsedConfig)
let clamped = [("mouse: hide", parsedConfig.hidesCursor && !config.hidesCursor),
               ("focus: follows-mouse",
                parsedConfig.focusFollowsMouse && !config.focusFollowsMouse),
               ("mouse: trackpad-scroll",
                parsedConfig.trackpadScroll.isLive && !config.trackpadScroll.isLive)]
    .filter(\.1).map(\.0)
if !clamped.isEmpty {
    log("\(clamped.joined(separator: ", ")) — not available on this system, and off for this run")
}

let menuBar = MenuBarItem(configPath: loader.path)
menuBar.configStatus = bootConfigError.map { .neverLoaded($0) } ?? .loaded
menuBar.onError = { log($0) }

let stackProbe = CGStackProbe(registry: registry)

let pinFence = PinFence(probe: stackProbe)

let focusSink = FocusSink(executable: Bundle.main.executableURL
                          ?? URL(fileURLWithPath: CommandLine.arguments[0]))
focusSink.onExit = { log("focus sink exited (\($0))") }
focusSink.start()

let truth = AXExecutor(registry: registry,
                       writer: AXWindowWriter(client: axClient, intent: focusIntent, sink: focusSink),
                       fence: pinFence, writes: frameWrites,
                       displays: { currentDisplays.monitors })

// A bundled daemon has launchd's bare PATH rather than the user's, so a failed `exec` must say so.
let launcher = ShellLauncher()
launcher.onOutcome = { log("exec: \($0)") }

let hoistPanels = HoistPanels(filmer: capture, probe: stackProbe,
                              scheduler: DispatchScheduler())

let peekPanels = PeekPanels(filmer: capture,
                            still: { [surfaceCache] in surfaceCache.surface(for: $0, at: $1) })

let desktopCapturer = DesktopCapturer()
let cornerSurvey = CornerSurvey()
cornerSurvey.isIdle = { [capture, desktopCapturer] in capture.isIdle && !desktopCapturer.isFilming }
hoistPanels.isIdle = { [capture, desktopCapturer] in capture.isIdle && !desktopCapturer.isFilming }

@MainActor func corner(of id: WindowId?, number: CGWindowID?) -> CornerReading? {
    CornerReading.preferred(id.flatMap(surfaceCache.corner(of:)), number.flatMap(cornerSurvey.corner(of:)))
}

let scrims = Scrims(filmer: desktopCapturer,
                    identify: { [weak registry] in registry?.id(forNumber: $0) },
                    standIn: { [weak peekPanels] in peekPanels?.standIn(for: $0) },
                    departed: { [weak registry] in registry?.departedNumbers ?? [] },
                    corner: { corner(of: $0, number: $1) })
scrims.surveyCorners = { [cornerSurvey] guessed, onScreen in
    cornerSurvey.retain(onScreen)
    cornerSurvey.survey(guessed)
}
cornerSurvey.onMeasured = { [weak scrims] in scrims?.cornersMeasured() }
// A peek appearing, moving or going is the stacking changing under the veils, with no set to say so.
peekPanels.onChange = { [weak scrims] in scrims?.expectMovement() }

// A succession re-points an id at another window: every picture held by that id is of the one before.
registry.onRebound = { [weak capture, weak hoistPanels, weak peekPanels] id in
    capture?.forgetStill(of: id)
    hoistPanels?.forgetPicture(of: id)
    peekPanels?.forgetPicture(of: id)
}

capture.concealed = { [weak scrims] in scrims?.concealedNumbers ?? [] }

let executor = CompositingExecutor(surface: compositor, hoists: hoistPanels, store: capture,
                                   truth: truth, pointer: pointer, scrims: scrims, peeks: peekPanels,
                                   launcher: launcher)

var captureHeadMs: [MonitorId: Double] = [:]

@MainActor func on(_ monitor: MonitorId) -> String {
    parts.count > 1 ? " [display \(monitor.raw)]" : ""
}

capture.onBatchResolved = { report in
    // The head lasts until the batch stops blocking the raise, which a `CoverMode` that stands in
    // makes earlier than its end.
    if report.isHead { captureHeadMs[report.monitor] = (report.gate ?? report.elapsed) * 1000 }
    log(String(format: "capture:%@ %@%d window%@ — raise at %@, done at %.0f ms%@%@%@",
               on(report.monitor),
               report.isHead ? "" : "+", report.windows, report.windows == 1 ? "" : "s",
               report.gate.map { String(format: "%.0f ms", $0 * 1000) } ?? "never",
               report.elapsed * 1000,
               report.base.map { String(format: " (base %.0f ms)", $0 * 1000) } ?? "",
               // Matched, over built-from: the two differing is a cover that came out exact anyway.
               report.stoodIn > 0 ? " (\(report.standing)/\(report.stoodIn) standing)" : "",
               report.missing > 0 ? " (\(report.missing) missing)" : "")
        + (report.timedOut ? " — DEADLINE" : ""))
}

executor.onCoverDismissed = { monitor, frames, seconds in
    // Here the capture plane is idle and the desktop may have moved underneath.
    scrims.desktopMayHaveChanged()
    cornerSurvey.resume()
    hoistPanels.desktopSettled()
    let head = captureHeadMs[monitor] ?? 0
    log(String(format: "transition:%@ %d frames in %.0f ms (%.0f fps); %.0f ms capture head → %.0f ms",
               on(monitor), frames, seconds * 1000, Double(frames) / max(seconds, 0.001),
               head, head + seconds * 1000))
}

let clock = DisplayLinkDriver(screen: bootDisplays.fastest ?? bootDisplays.screens[0])

let runtime = Runtime(
    state: State(config: config),
    executor: executor,
    clock: clock,
    hold: DispatchHoldTimer())

/// `shownWorkspaces` is acting display first.
@MainActor func showWorkspaces(_ state: State) {
    let shown = state.monitors.shownWorkspaces
    menuBar.setWorkspaces(state.monitors.shown, elsewhere: Array(shown.dropFirst()))
}

let desktop = DesktopPublisher(names: GuideNames())

let presentation = PresentationPublisher(drawn: { compositor.drawn },
                                         number: { registry.record($0)?.number })
executor.onPresented = { presentation.presented() }

showWorkspaces(runtime.state)
runtime.onStateChanged = { state in
    showWorkspaces(state)
    for entry in parts.values { entry.guide.stateChanged(state) }
    desktop.stateChanged(state)
}

// Logged: a key that correctly changes nothing looks just like a chord that never registered.
let hotkeys = HotkeyManager(
    binder: SplitHotkeyBinder(carbon: CarbonHotkeyBinder(), function: FunctionKeyTap()),
    sink: EventSink { event in
        if case .command(let command) = event {
            log("key: \(command.words.joined(separator: " "))")
        }
        runtime.sink(event)
    })

// Logged for the same reason, the edges only: between them is one event per painted frame.
let gestures = GestureRecognizer(tapper: gestureTap, scheduler: DispatchScheduler(),
                                 sink: EventSink { event in
    switch event {
    case .trackpadScrollBegan:
        log("trackpad: scroll began")
    case .trackpadScrollEnded(let velocity):
        log(String(format: "trackpad: scroll ended at %+.2f pads/s", velocity))
    default:
        break
    }
    runtime.sink(event)
})

clock.onFrame = { [gestures] in gestures.drain() }

@MainActor func applyKeys(_ config: Config) {
    let outcome = hotkeys.apply(config.keys)
    guard !outcome.isUnchanged else { return }
    log(config.keys.isEmpty
        ? "keys: none bound — add a [keys] table to \(loader.path)"
        : "keys: \(outcome.summary)")
}

// A broken file's bindings are unknown, and binding none would look like the user's choice.
if bootConfigError == nil { applyKeys(config) }

let watcher = WorldWatcher(
    source: observation,
    enumerator: AXEnumerator(source: AXWindowSource(client: axClient), registry: registry),
    registry: registry,
    scheduler: DispatchScheduler(),
    intent: focusIntent,
    writes: frameWrites,
    sink: runtime.sink,
    heartbeat: DispatchHeartbeat())

// A scan that gave up leaves a window simply unmanaged, with nothing else to say so.
watcher.onIncompleteScan = { report in
    log("scan gave up: \(report.summary)")
}

// The sweep's other reader: a mask cut against the window server has no event of its own for a window
// emira never managed leaving the glass, and a cut that changes nothing paints nothing.
watcher.onStackChanged = { [weak scrims] in scrims?.recut() }

// An announced window reaches the glass milliseconds later, under whatever veil it lands on.
watcher.onWindowAnnounced = { [weak scrims] in scrims?.expectArrival() }

// A window can leave where a mask was cut around it with no set on the way: on its own account, or under
// a write whose landing is seconds off. The plane reads the server until both have finished.
watcher.onWindowMoved = { [weak scrims] in scrims?.expectMovement() }
frameWrites.onBegin = { [weak scrims] in scrims?.expectMovement() }
// A window can go into full screen under a write and show it in nothing but the landing.
frameWrites.onLanded = { [weak watcher] id, frame in watcher?.landed(id, at: frame) }
scrims.isWriting = { frameWrites.isActive }

// A click or an activation can restack the desktop with no focus report behind it; the hoists read the
// stacking again rather than wait for their next round.
watcher.onRestacked = { [weak hoistPanels] in hoistPanels?.mayHaveRestacked() }

watcher.isPainting = { runtime.state.motion.needsFrames }
hoistPanels.isPainting = { runtime.state.motion.needsFrames }
hoistPanels.isFocusSettling = { [focusIntent] in !focusIntent.isQuiet }
scrims.isPainting = { runtime.state.motion.needsFrames }

if ProcessInfo.processInfo.environment["EMIRA_TRACE"] == "1" {
    var burstStart: UInt64 = 0
    var previous: UInt64 = 0
    runtime.onReduce = { event, effects in
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if previous == 0 || now &- previous > 400_000_000 {
            burstStart = now
            FileHandle.standardError.write(Data("\n--- trace ---\n".utf8))
        }
        previous = now
        var line = String(format: "%.4f %7.1f  %@\n", Double(now) / 1e9,
                          Double(now &- burstStart) / 1e6, "\(event)")
        for effect in effects { line += "         → \(effect)\n" }
        FileHandle.standardError.write(Data(line.utf8))
    }
    // `CoverMode.immediateFresh`'s standing cost, which no reduce shows: it films with nothing in the pump.
    capture.onRefreshed = { windows, elapsed in
        log(String(format: "refresh: %d window%@ in %.0f ms", windows, windows == 1 ? "" : "s",
                   elapsed * 1000))
    }
}

let pointerFocus = PointerFocus(state: { runtime.state }, sink: runtime.sink)
let pointerWake = PointerWake(sink: runtime.sink)
pointer.onCursorHidden = { [pointerWake] hidden in pointerWake.setArmed(hidden) }

let pointerSamples = PointerSamples(focus: pointerFocus, wake: pointerWake)
watcher.onPointerMoved = { [pointerSamples] point in pointerSamples.pointerMoved(to: point) }
pointer.onWarp = { [pointerSamples] point in pointerSamples.pointerWarped(to: point) }

/// Defined below everything it touches: top-level `let`s initialize in order and aren't lazy, so a call
/// made before one of them would read zeroed memory.
@MainActor func applyShellConfig(_ config: Config) {
    for entry in parts.values {
        entry.reconstruction.animation = config.windowAnimation
        entry.reconstruction.motionBlur = config.motionBlur
        entry.reconstruction.veil = { [weak scrims] in scrims?.veil(of: $0) ?? 0 }
        entry.reconstruction.backdrop = { [weak scrims] in scrims?.backdrop(of: $0) }
    }
    // With no cover raised there is no mode to raise it by, and nothing for a refresh to stand in for.
    let cover = config.transitionMode.covers ? config.coverMode : .exact
    capture.mode = cover
    pinFence.holdTimeout = config.holdTimeout
    executor.transitionMode = config.transitionMode
    scrims.setBlur(config.unfocusedBlur)
    pointer.recentres = config.mouseFollowsFocus.recentres
    let keepsStills = cover.standsIn
        || (config.guide.preview.enabled && config.guide.preview.content == .stills)
    surfaceCache.keepsStills = keepsStills
    if !keepsStills { surfaceCache.removeAll() }
    observation.observePointerMotion(config.focusFollowsMouse || config.hidesCursor)
    pointerFocus.isEnabled = config.focusFollowsMouse
    gestures.observe(config.trackpadScroll.isLive)
}

applyShellConfig(config)

/// `index` is the fallback display id for a screen AppKit gives no number.
@MainActor func buildDisplay(_ info: MonitorInfo, _ screen: NSScreen, at index: Int,
                             in geometry: ScreenGeometry) -> DisplayParts {
    let overlay = Overlay(screen: screen, geometry: geometry)
    let panel = GuidePanel(screen: screen, geometry: geometry, insets: info.struts)
    let guide = Guide(panel: panel, monitor: info.id, icons: GuideIcons(), names: GuideNames(),
                      scheduler: DispatchScheduler(),
                      still: { [surfaceCache] id in surfaceCache.anySurface(for: id)?.image })
    guide.prime(runtime.state)
    let reconstruction = Reconstruction(overlay: overlay, monitor: info.id, store: capture)
    // Here, not in `applyShellConfig`: no setting moves a measured radius.
    reconstruction.cornerRadius = { [registry] in corner(of: $0, number: registry.record($0)?.number)?.radius }
    return DisplayParts(
        info: info,
        overlay: overlay,
        reconstruction: reconstruction,
        capturer: SCKCapturer(displayId: ScreenGeometry.displayId(of: screen, at: index),
                              scale: screen.backingScaleFactor),
        panel: panel,
        guide: guide)
}

@MainActor func syncDisplays(_ displays: AttachedDisplays) {
    currentDisplays = displays
    let flipped = displays.geometry.flipHeight != partsFlipHeight
    partsFlipHeight = displays.geometry.flipHeight

    var next: [MonitorId: DisplayParts] = [:]
    for (index, info) in displays.monitors.enumerated() {
        if !flipped, let kept = parts[info.id], kept.info == info {
            next[info.id] = kept
            continue
        }
        parts[info.id].map(retireDisplay)
        next[info.id] = buildDisplay(info, displays.screens[index], at: index,
                                     in: displays.geometry)
    }
    for (id, gone) in parts where next[id] == nil { retireDisplay(gone) }
    parts = next

    compositor.setSurfaces(parts.map { ($0.key, $0.value.reconstruction as any CoverSurface) })
    capture.setCapturers(parts.map { ($0.key, $0.value.capturer as any SurfaceCapturer) })
    // The panels re-apply their current sets themselves: the core won't re-emit one just because the
    // screens changed.
    let scales = Dictionary(uniqueKeysWithValues: zip(displays.monitors, displays.screens)
        .map { ($0.id, $1.backingScaleFactor) })
    hoistPanels.setDisplays(geometry: displays.geometry, scales: scales)
    peekPanels.setDisplays(geometry: displays.geometry, displays: zip(displays.monitors, displays.screens)
        .map { ($0.id, $0.frame, $1.backingScaleFactor) })
    desktopCapturer.setScales(scales)
    scrims.setDisplays(zip(displays.monitors, displays.screens)
        .map { ($0.id, $0.frame, $1.backingScaleFactor) }, geometry: displays.geometry)
    if let fastest = displays.fastest { clock.retarget(to: fastest) }
    for entry in parts.values {
        entry.reconstruction.animation = config.windowAnimation
        entry.reconstruction.motionBlur = config.motionBlur
        entry.reconstruction.veil = { [weak scrims] in scrims?.veil(of: $0) ?? 0 }
        entry.reconstruction.backdrop = { [weak scrims] in scrims?.backdrop(of: $0) }
    }
}

@MainActor func retireDisplay(_ gone: DisplayParts) {
    gone.overlay.retire()
    gone.panel.retire()
}

syncDisplays(bootDisplays)

// The core first: `screensChanged` closes every cover, and each dismissal must reach the surface that
// raised it.
screenWatcher.onChange = { displays in
    log("displays: \(displays.monitors.map { "\($0.id.raw)" }.joined(separator: ", "))")
    runtime.dispatch(.screensChanged(displays.monitors))
    capture.forgetKeptStills()
    syncDisplays(displays)
}
screenWatcher.start()

var isManaging = false

@MainActor func startManaging() {
    guard !isManaging else { return }
    isManaging = true
    runtime.dispatch(.screensChanged(currentDisplays.monitors))
    watcher.start { report in
        log("enumerated \(report.summary)")
        log("managing \(runtime.state.layout.allWindowIds.count) windows on "
            + "\(runtime.state.layout.kind.rawValue) workspace \(runtime.state.monitors.shown) "
            + "of \(runtime.state.workspaces.materialized.count), "
            + "\(runtime.state.world.monitors.count) display(s)")
    }
}

if bootConfigError == nil { startManaging() }

var overrides = ConfigOverrides()

@MainActor func reconfigure() {
    let live = applyEnvironment(to: overrides.applied(to: parsedConfig))
    runtime.dispatch(.configChanged(live))
    applyKeys(live)
    applyShellConfig(live)
}

@MainActor func applyOverride(_ intent: OverrideIntent) {
    let changed: Bool
    do {
        changed = try overrides.apply(intent)
    } catch let error as ConfigSyntaxError {
        log("override: \(error.message)")
        return
    } catch {
        log("override: \(error)")
        return
    }
    guard changed else { return }
    log(overrides.isEmpty ? "config: no overrides — running on the file"
                          : "config: overriding \(overrides.lines.joined(separator: ", "))")
    menuBar.overrides = overrides.lines
    // Before a file has parsed there is nothing to lay these over, and the reading that parses takes them.
    guard isManaging else { return }
    reconfigure()
}

// Off the pump: a reload dispatches, and everywhere else it runs from a clean stack.
executor.onOverride = { intent in
    DispatchQueue.main.async { MainActor.assumeIsolated { applyOverride(intent) } }
}
// Straight in rather than through the vocabulary: a click is not the hand on the keyboard, so it must not
// hide the pointer the way a command that did something does.
menuBar.onResetOverrides = { applyOverride(.reset(key: nil)) }

loader.onLoad = { result in
    // Tells an open settings window, so its draft doesn't clobber an edit made elsewhere.
    menuBar.configFileChanged()
    switch result {
    case .success(let parsed):
        parsedConfig = parsed
        log("config: reloaded \(loader.path)")
        reconfigure()
        menuBar.configStatus = .loaded
        // Last, so the boot scan places windows under the config it waited for.
        startManaging()
    case .failure(let error):
        if isManaging {
            log("config: \(error) — keeping the previous settings")
            menuBar.configStatus = .broken("\(error)")
        } else {
            log("config: \(error) — still not managing windows")
            menuBar.configStatus = .neverLoaded("\(error)")
        }
    }
}
loader.start()

let socketPath = Wire.socketPath()
let server = SocketServer(path: socketPath) { request in
    let reply = RequestRouter.reply(to: request, from: runtime, desktop: desktop,
                                    presentation: presentation)
    log("\(request.command.words.joined(separator: " ")) "
        + "(pid \(request.client.pid)) → \(summary(of: reply))")
    return reply
}

desktop.watchers = server
presentation.watchers = server

do {
    try server.start()
} catch {
    die("emira can't open its control socket at \(socketPath): \(error). "
        + "Another copy may already be running.")
}
log("listening on \(socketPath) (pid \(ProcessInfo.processInfo.processIdentifier))")

let teardown = Teardown(executor: truth, scheduler: DispatchScheduler())

var isShuttingDown = false

@MainActor func shutdown() {
    guard !isShuttingDown else { return }
    isShuttingDown = true
    log("shutting down")

    watcher.stop()
    screenWatcher.stop()
    // Quitting has no next command to unhide on.
    pointer.restoreCursor()
    hoistPanels.retireAll()
    peekPanels.retireAll()
    hotkeys.stop()
    gestures.stop()
    loader.stop()
    server.stop()

    teardown.run(placing: runtime.state) { report in
        log(report.windows == 0
            ? "no managed windows to place"
            : "cascaded \(report.windows) window\(report.windows == 1 ? "" : "s")"
              + (report.timedOut ? " (\(report.unlanded) did not answer)" : ""))
        exit(0)
    }
}

menuBar.onQuit = { shutdown() }

// A registered chord fires whatever is focused, so a bound ⌘A would never reach a settings field.
menuBar.onSettingsVisible = { visible in
    if visible { hotkeys.suspend() } else { hotkeys.resume() }
}

// `SIG_IGN` first: the default disposition still fires before a `DispatchSourceSignal` sees the signal.
let shutdownSources: [DispatchSourceSignal] = [SIGINT, SIGTERM].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { shutdown() } }
    source.resume()
    return source
}

// A released `DispatchSourceSignal` stops delivering.
withExtendedLifetime(shutdownSources) {
    app.run()
}
