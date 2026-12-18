import Foundation
import EmiraConfig
import EmiraCore
import EmiraMotion

public enum Catalog {

    /// `nil` holds the stage. The draft is an input because a script's shape can be the value: a ladder
    /// walks one beat per rung. `scripted` comes before the schema, since the four `outer-gap` edges are
    /// keys the file spells and the schema doesn't.
    public static func take(for key: String, config: Config) -> Take? {
        if let take = binding(key, config) { return take }
        if let take = scripted(key, config) { return take }
        guard notDemonstrable[key] == nil else { return nil }
        let section = ConfigSchema.setting(for: key)?.section
            ?? ConfigSchema.bespoke.first { $0.key == key }?.section
        guard let section else { return nil }
        return self.take(for: section)
    }

    public static func take(for section: Setting.Section) -> Take {
        switch section {
        case .layout, .animation:
            return Take(scene: Scenes.threeColumns)
        case .guide:
            return Take(scene: Scenes.guided)
        case .drawers:
            return Take(scene: Scenes.drawer(DrawerSettings()), showsFocus: false)
        case .focus:
            return Take(scene: Scenes.fourColumns)
        case .pointer:
            return Take(scene: Scenes.twoColumns)
        case .keys:
            // The long strip, which most verbs with a picture play over.
            return Take(scene: Scenes.longStrip)
        case .windowRules:
            // Nothing asks, but the switch is total so a new section is a compile error here.
            return Take(scene: Scenes.threeColumns)
        }
    }

    // The bindings

    /// The chord is parsed rather than compared as text, since the key is spelled as the file spells it.
    /// The command is read from the draft, so the row follows the command popup.
    private static func binding(_ key: String, _ config: Config) -> Take? {
        let prefix = "keys."
        guard key.hasPrefix(prefix), let chord = try? KeyChord.parse(String(key.dropFirst(prefix.count)))
        else { return nil }
        guard let binding = config.keys.first(where: { $0.chord == chord }) else { return nil }

        let spelling = binding.spelling
        let verb = String(spelling.prefix { !$0.isWhitespace })
        guard let take = demonstration(of: verb, config) else { return nil }
        return take.badged(spelling)
    }

    /// Each take is the mock doing what the verb names, never a rearrangement that happens to look like
    /// it.
    private static func demonstration(of verb: String, _ config: Config) -> Take? {
        switch verb {

        // Far enough that the viewport has to follow.
        case "focus":
            return Take(scene: Scenes.longStrip,
                        beats: [(0.8, .focusRight), (1.8, .focusRight),
                                (3.0, .focus(Scenes.longStripFirst))],
                        period: 4.2)

        // Pure translation across a full screen, so what moves is one column and nothing else.
        case "move-window":
            return Take(scene: Scenes.threeAcross,
                        beats: [(0.9, .moveColumn(ColumnId(91), to: 2)),
                                (2.4, .moveColumn(ColumnId(91), to: 0))],
                        period: 3.9)

        case "cycle-width":
            return Scenes.widthLadder(config)
        case "cycle-height":
            return Scenes.heightLadder(config)

        // `shrink` has no beat of its own, so it's scripted as the width it arrives at.
        case "grow":
            return Take(scene: Scenes.detentPair,
                        beats: [(0.9, .grow(.percent(Scenes.growStep))),
                                (2.6, .widthOverride(.proportion(0.35), column: ColumnId(71)))],
                        period: 4.0)
        case "shrink":
            return Take(scene: Scenes.detentPair,
                        beats: [(0.9, .widthOverride(.proportion(0.20), column: ColumnId(71))),
                                (2.6, .widthOverride(.proportion(0.35), column: ColumnId(71)))],
                        period: 4.0)

        case "layout":
            return Take(scene: Scenes.threeColumns,
                        beats: [(0.9, .setLayout(.stack)), (2.6, .setLayout(.strip))],
                        period: 4.0)

        // The strip's full width, not macOS's full screen: the neighbours scroll away rather than a
        // Space opening.
        case "fullscreen":
            return Take(scene: Scenes.threeColumns,
                        beats: [(0.9, .widthOverride(.proportion(1), column: ColumnId(2))),
                                (2.6, .widthOverride(nil, column: ColumnId(2)))],
                        period: 4.0)

        default:
            return nil
        }
    }

    public static let notDemonstrableVerbs: [String: String] = [
        "consume-or-expel": """
        Changes which column a window belongs to, and no beat moves a window between a column and its \
        neighbour — the mock scripts focus, widths and whole-column moves. A take would have to invent \
        the mechanism rather than show it.
        """,

        "center-column": """
        Scrolls the viewport on its own, and the mock only ever moves the strip as a consequence of \
        focusing something. A take would be playing `focus` and calling it by another name.
        """,

        "close-window": """
        Takes a window off the desktop, and no beat removes one — every set is fixed for the life of \
        its take, which is what lets the view pool a layer per mock window.
        """,

        "float": """
        Takes a window off the strip, and a `MockFloat` is part of a *set* rather than something a beat \
        can produce. A take would have to cut between two sets, which reads as the preview restarting.
        """,

        "pin": """
        Holds a window at the edge of the display and takes it off the strip, and a window off the strip \
        is part of a *set* rather than something a beat can produce — `float`'s reason, plus one of its \
        own: the mock has no clear area, so the strip it narrows is not a thing the preview has.
        """,

        "focus-pinned": """
        Moves focus between the pinned windows and the strip, and the mock pins nothing. A take would \
        have to invent the pin before it could focus it.
        """,

        "toggle-drawer": Self.noDrawer,
        "open-drawer": Self.noDrawer,
        "close-drawer": Self.noDrawer,
        "move-into-drawer": Self.noDrawer,
        "move-out-of-drawer": Self.noDrawer,
        "toggle-in-drawer": Self.noDrawer,

        "focus-workspace": Self.oneWorkspace,
        "move-to-workspace": Self.oneWorkspace,
        "move-to-workspace-and-focus": Self.oneWorkspace,

        "focus-monitor": Self.oneDisplay,
        "move-to-monitor": Self.oneDisplay,
        "move-to-monitor-and-focus": Self.oneDisplay,
        "move-workspace-to-monitor": Self.oneDisplay,
        "move-workspace-to-monitor-and-focus": Self.oneDisplay,

        "exec": """
        Launches something, and says nothing about the desktop — a window the process opens arrives \
        later as an ordinary creation. The mock has no apps to launch and no dock to launch them from.
        """,

        "config": """
        Changes a setting rather than the desktop, so what it looks like is whatever the setting it names         looks like — and that setting already has its own row and its own preview. A take would be         borrowing one of those and calling it this verb.
        """,

        "watch": """
        A read that stays open, answered over the socket for as long as someone listens. It reports the \
        desktop and changes nothing on it, which is the one case where a still picture is the honest one.
        """,
    ]

    private static let oneWorkspace = """
    The mock is a single workspace, so there is nowhere for a window to go and nothing to switch to. \
    A take would have to cut to a second desktop, which is the preview restarting rather than a command \
    running.
    """

    /// The drawer settings show one standing open, which is geometry; the verbs are its coming and going.
    private static let noDrawer = """
    Brings a window from off every workspace over the strip, or puts one there, and the mock's windows \
    are a fixed set: a float stands where it stands for the life of its take. A take would have to cut \
    between a set with the drawer and one without, which reads as the preview restarting.
    """

    private static let oneDisplay = """
    The mock is a single display. Every monitor verb's whole content is the *other* screen, and a set \
    with one screen in it cannot show a window arriving on another.
    """

    public static let notDemonstrable: [String: String] = [
        "animation.hold-timeout": noCover,
        "animation.workspace.style": oneWorkspace,
        "animation.workspace.pinch.depth": oneWorkspace,
        "animation.workspace.pinch.damping-ratio": oneWorkspace,
        "animation.workspace.pinch.duration": oneWorkspace,
        "animation.workspace.pinch.overlap": oneWorkspace,
        "animation.drawer.style": noDrawer,
    ]

    private static let noCover = """
    The preview has no cover: no truth plane, nothing to place, nothing that can refuse. A take miming \
    one would have to invent both a hung app and a cover to drop, and would be teaching a mechanism the \
    mock does not have.
    """

    /// `nil` where the section's set at rest already shows the setting, by geometry alone.
    private static func scripted(_ key: String, _ config: Config) -> Take? {
        switch key {

        // The same set framed two ways: the seam between two columns and the seam inside one, a right
        // angle apart at the same push-in.
        case "layout.column-gap":
            return Take(scene: Scenes.threeColumns, camera: .seams(slack: 0.25), showsFocus: false)
        case "layout.window-gap":
            return Take(scene: Scenes.threeColumns, camera: .stackSeam, showsFocus: false)

        // Wide, since the value is measured from the screen's own edges; only the edge under the pointer
        // is marked.
        case "layout.outer-gap-top":
            return Take(scene: Scenes.threeColumns, mark: .outerGap(.top), showsFocus: false)
        case "layout.outer-gap-left":
            return Take(scene: Scenes.threeColumns, mark: .outerGap(.left), showsFocus: false)
        case "layout.outer-gap-bottom":
            return Take(scene: Scenes.threeColumns, mark: .outerGap(.bottom), showsFocus: false)
        case "layout.outer-gap-right":
            return Take(scene: Scenes.threeColumns, mark: .outerGap(.right), showsFocus: false)

        // No ring: the setting is about where a workspace starts, not the focused window.
        case "layout.default":
            return Take(scene: Scenes.threeColumns.laidOut(config.defaultLayout), showsFocus: false)

        // The column being revealed starts partly off the right edge: under `off` it stops flush with
        // it, and under `on` it carries on to the middle.
        case "layout.center-focused-column":
            return Scenes.strideRight

        case "layout.resize-detent":
            return Scenes.growDetent

        case "layout.interactive-resize":
            return Scenes.handResize

        case "layout.width-presets":
            return Scenes.widthLadder(config)
        case "layout.height-presets":
            return Scenes.heightLadder(config)

        case "focus.system-events":
            return Scenes.systemEvents
        case "focus.follows-pointer":
            return Scenes.pointerCrosses

        case "pointer.hide":
            return Scenes.pointerHides
        case "pointer.follows-focus":
            return Scenes.pointerRungs
        case "trackpad.scroll", "trackpad.scroll-direction":
            return Scenes.trackpadSwipe

        case "animation.snap-all":
            return Scenes.rearrange
        // Every take staggers under `off`, but this is the one whose head shows what `exact` pays.
        case "animation.cover":
            return Scenes.coverTrade

        case "animation.fill":
            return Scenes.widthLadder(config).looking(.stack)

        // A scroll, since `slide-pinch` differs from `slide` only while the view travels.
        case "animation.window.style":
            return Scenes.strideRight

        // Each paced by the spring being edited: one complete motion, then rest, whatever the slider
        // says.
        case "animation.spring.stiffness", "animation.spring.damping-ratio":
            return Scenes.translate.paced(by: Scenes.beat(config.spring, over: 1200))
        // The smear is at its longest where the step is, which is a scroll at the spring's peak.
        case "animation.motion-blur", "animation.motion-blur-attack":
            return Scenes.strideRight.paced(by: Scenes.beat(config.spring, over: 900))
        // Paced by the spring, which the pinch is timed to.
        case "animation.window.pinch.depth", "animation.window.pinch.damping-ratio":
            return Scenes.strideRight.paced(by: Scenes.beat(config.spring, over: 900))
        case "trackpad.glide.stiffness", "trackpad.glide.damping-ratio":
            return Scenes.trackpadSwipe.paced(by: Scenes.beat(config.glideSpring, over: 400))

        // A close framing and a life cycle are exclusive: a lens pushed in on a guide that isn't up
        // frames only wallpaper. So the two settings about the life cycle play it wide, and the rest are
        // geometry.
        case "guide.preview.enabled", "guide.preview.duration":
            return Scenes.guideLife(config, .preview)
        case "guide.preview.position", "guide.preview.width":
            // Wide: a corner is only a corner against the whole screen, and the width is a fraction of
            // the working width.
            return Take(scene: Scenes.guided)
        case "guide.preview.content", "guide.preview.span":
            return Take(scene: Scenes.guided, camera: .guidePanel(.preview))
        case "guide.preview.gap":
            return Take(scene: Scenes.guided, camera: .guideCorner(.preview))

        // The draft's own drawer, standing open over the strip.
        case "drawers.padding-top", "drawers.padding-left", "drawers.padding-bottom",
             "drawers.padding-right", "drawers.backdrop-opacity":
            return Take(scene: Scenes.drawer(config.drawers), showsFocus: false)

        case "guide.names.enabled", "guide.names.duration":
            return Scenes.guideLife(config, .names)
        case "guide.names.position", "guide.names.width":
            // Wide, for the minimap's reason.
            return Take(scene: Scenes.guided)
        case "guide.names.gap":
            return Take(scene: Scenes.guided, camera: .guideCorner(.names))
        case "guide.names.font-size", "guide.names.lowercase", "guide.names.max-columns":
            return Take(scene: Scenes.guided, camera: .guidePanel(.names))

        default:
            return nil
        }
    }
}

/// Ids are stable for the life of the process, which lets the view pool a layer per mock window.
public enum Scenes {

    static func window(_ n: UInt64, _ role: MockRole) -> MockWindow {
        MockWindow(id: WindowId(n), role: role)
    }

    public static let threeColumns = Scene(
        columns: [
            MockColumn(id: ColumnId(1), windows: [window(1, .browser)]),
            MockColumn(id: ColumnId(2), windows: [window(2, .terminal), window(3, .editor)]),
            MockColumn(id: ColumnId(3), windows: [window(4, .music)]),
        ],
        focus: WindowId(2))

    public static let fourColumns = Scene(
        columns: [
            MockColumn(id: ColumnId(11), windows: [window(11, .editor)], widthPreset: 1),
            MockColumn(id: ColumnId(12), windows: [window(12, .browser)], widthPreset: 1),
            MockColumn(id: ColumnId(13), windows: [window(13, .terminal)], widthPreset: 1),
            MockColumn(id: ColumnId(14), windows: [window(14, .chat)], widthPreset: 1),
        ],
        focus: WindowId(11))

    /// Long, since `scale = min(width, 1) / span` shrinks the minimap on a set that fits one screen, and
    /// with one column stacked so the names guide's count has something to count.
    public static let guided = Scene(
        columns: zip(101..., [[MockRole.editor], [.browser], [.terminal, .editor], [.chat],
                              [.notes], [.music], [.editor], [.browser]]).map { id, stack in
            MockColumn(id: ColumnId(UInt64(id)),
                       windows: stack.enumerated().map {
                           window(UInt64(id) + UInt64($0.offset) * 100, $0.element)
                       },
                       widthPreset: 1)
        },
        focus: WindowId(101),
        hasGuide: true)

    public static let guidedFirst = WindowId(101)

    /// The period follows the `duration` being edited, so the guide always goes away before the loop
    /// restarts.
    static func guideLife(_ config: Config, _ style: GuideStyle) -> Take {
        // A beat of nothing first, so the arrival is watched rather than already there.
        let raise = 0.6
        let cycle = max(config.guide.table(of: style).duration, 0.3) + 1.1
        return Take(scene: guided,
                    beats: [(raise, .focusRight), (raise + cycle, .focus(guidedFirst))],
                    period: raise + cycle * 2)
    }

    public static let fourColumnsFirst = WindowId(11)

    /// Three screens of content, so a reveal has something off the edge to reveal. The width is the
    /// draft's own second preset.
    public static let longStrip = Scene(
        columns: zip(31..., [MockRole.editor, .browser, .terminal, .chat, .notes, .music]).map {
            MockColumn(id: ColumnId(UInt64($0.0)), windows: [window(UInt64($0.0), $0.1)],
                       widthPreset: 1)
        },
        focus: WindowId(31))

    public static let longStripFirst = WindowId(31)

    /// A rest on each arrival: what the setting decides is where each reveal lands.
    static let strideRight = Take(
        scene: longStrip,
        beats: [(1.0, .focusRight), (2.0, .focusRight), (3.0, .focusRight),
                (4.2, .focus(longStripFirst))],
        period: 5.4)

    public static let twoColumns = Scene(
        columns: [
            MockColumn(id: ColumnId(21), windows: [window(21, .notes)], widthPreset: 1),
            MockColumn(id: ColumnId(22), windows: [window(22, .browser)], widthPreset: 1),
        ],
        focus: WindowId(21),
        pointer: MockPointer(at: .window(WindowId(21))),
        pointerFocus: .always)

    static let handTravel: Double = 0.5

    public static let hoverStrip = Scene(
        columns: [
            MockColumn(id: ColumnId(41), windows: [window(41, .editor)], widthPreset: 0),
            MockColumn(id: ColumnId(42), windows: [window(42, .browser)], widthPreset: 0),
            MockColumn(id: ColumnId(43), windows: [window(43, .terminal)], widthPreset: 1),
        ],
        focus: WindowId(41),
        pointer: MockPointer(at: .window(WindowId(41))),
        pointerFocus: .whenConfigured)

    /// The third column starts off the right edge, so crossing into it also scrolls the strip to reveal
    /// it, which is emira's own clause of the setting.
    static let pointerCrosses = Take(
        scene: hoverStrip,
        beats: [(1.0, .hover(.window(WindowId(42)), over: handTravel)),
                (2.4, .hover(.window(WindowId(43)), over: handTravel)),
                (4.0, .hover(.window(WindowId(41)), over: handTravel))],
        period: 5.6)

    /// A picture per rung. A: focus moves to a window the pointer isn't in (`off`). C: the pointer
    /// crosses a seam and moves focus itself (`force`). B: focus lands on the window the pointer is
    /// already inside (`lazy`), so the hand walks back first, the transit having warped it under three
    /// rungs.
    static let pointerRungs = Take(
        scene: twoColumns,
        beats: [(1.1, .focus(WindowId(22))),                                      // A
                (2.5, .hover(.inside(WindowId(21), x: 0.3, y: 0.72),
                             over: handTravel)),                                  // C
                (3.9, .focus(WindowId(22))),                                      // transit — an A
                (4.7, .pointer(.inside(WindowId(21), x: 0.3, y: 0.72),
                               over: handTravel)),                                // the hand walks back
                (5.9, .focus(WindowId(21))),                                      // B
                (7.2, .pointer(.window(WindowId(21)), over: handTravel))],        // home
        period: 8.4)

    static let rung: Double = 0.9

    /// The spring's settle over `distance`, plus a rest: `(1 + u)e^(−u) = ε/D` solved for `u`, with the
    /// underdamped case taken under the same envelope.
    static func beat(_ spring: SpringParams, over distance: Double) -> Double {
        let omega = max(spring.naturalFrequency, 1e-6)
        let epsilon = 0.5
        let ratio = max(min(epsilon / max(distance, epsilon), 0.9), 1e-9)
        // Monotone in `u`, so bisection, where a Newton step can wander near the flat end.
        var low = 0.0, high = 40.0
        for _ in 0..<60 {
            let mid = (low + high) / 2
            if (1 + mid) * exp(-mid) > ratio { low = mid } else { high = mid }
        }
        let settle = (low + high) / 2 / (omega * max(spring.dampingRatio, 0.2))
        // Floored and capped so a dial dragged to an extreme leaves a loop someone can still watch.
        return min(max(settle + 0.35, 0.5), 2.6)
    }

    /// `cycleWidth` rather than a spelled rung, so the return to the first is played rather than
    /// rewound. The extra rung is the rest.
    static func widthLadder(_ config: Config) -> Take {
        let rungs = max(config.widthPresets.count, 1)
        return Take(scene: threeColumns,
                    beats: (1...rungs).map { (Double($0) * rung, Beat.cycleWidth) },
                    period: Double(rungs + 1) * rung)
    }

    /// Ends on auto, the rung the field can't spell, as cycling does.
    static func heightLadder(_ config: Config) -> Take {
        let rungs = config.heightPresets.count
        let focus = threeColumns.focus
        let ladder: [Int?] = (0..<rungs).map { $0 } + [nil]
        return Take(scene: threeColumns, camera: .stack,
                    beats: ladder.enumerated().map {
                        (Double($0.offset + 1) * rung, Beat.heightPreset($0.element, window: focus))
                    },
                    period: Double(rungs + 2) * rung)
    }

    /// A window on screen, one off the right edge and a float: the three targets the rungs tell apart.
    public static let systemTargets = Scene(
        columns: [
            MockColumn(id: ColumnId(61), windows: [window(61, .editor)], widthPreset: 1),
            MockColumn(id: ColumnId(62), windows: [window(62, .browser)], widthPreset: 1),
            MockColumn(id: ColumnId(63), windows: [window(63, .terminal)], widthPreset: 1),
        ],
        focus: WindowId(61),
        floats: [MockFloat(window: window(64, .chat),
                           at: Rect(x: 0.30, y: 0.22, width: 0.30, height: 0.44))])

    /// The strip with a drawer open over it, where its padding puts it.
    static func drawer(_ settings: DrawerSettings) -> Scene {
        Scene(columns: threeColumns.columns, focus: WindowId(65),
              floats: [MockFloat(window: window(65, .music), inDrawer: settings.padding)])
    }

    /// Each rung answers a different pattern of taken and declined across the three targets.
    static let systemEvents = Take(
        scene: systemTargets,
        beats: [(0.8, .cue(.keys("⌘⇥"))), (0.8, .systemFocus(WindowId(63))),
                (1.9, .cue(nil)),
                (2.3, .focus(WindowId(61))),
                (3.0, .cue(.keys("⌘⇥"))), (3.0, .systemFocus(WindowId(62))),
                (4.1, .cue(nil)),
                (4.5, .focus(WindowId(61))),
                (5.2, .cue(.keys("⌘⇥"))), (5.2, .systemFocus(WindowId(64))),
                (6.3, .cue(nil)),
                (6.7, .focus(WindowId(61)))],
        period: 7.8)

    /// Filling the screen exactly, so every window that moves stays on it and a half-arranged strip
    /// shows.
    public static let threeAcross = Scene(
        columns: [
            MockColumn(id: ColumnId(91), windows: [window(91, .editor)]),
            MockColumn(id: ColumnId(92), windows: [window(92, .browser)]),
            MockColumn(id: ColumnId(93), windows: [window(93, .terminal)]),
        ],
        focus: WindowId(91))

    /// Held frames either side, so the shape of the change is what differs between the rungs, and
    /// `snap`'s cut reads as atomicity rather than a dropped animation.
    static let rearrange = Take(
        scene: threeAcross,
        beats: [(1.2, .cue(.command("move-window right"))), (1.2, .moveColumn(ColumnId(91), to: 2)),
                (2.1, .cue(nil)),
                (3.0, .cue(.command("move-window left"))), (3.0, .moveColumn(ColumnId(91), to: 0)),
                (3.9, .cue(nil))],
        period: 5.0)

    /// Pure translation, so the spring is the only thing in the shot.
    static let translate = Take(
        scene: threeAcross,
        beats: [(1.0, .moveColumn(ColumnId(91), to: 2)),
                (2.6, .moveColumn(ColumnId(91), to: 0))],
        period: 4.2)

    /// `exact` pauses, then moves sharp; the `immediate` rungs move at once and sharpen as the app
    /// catches up. A width change rides along, since a stale still only shows where its rect changes
    /// shape.
    static let coverTrade = Take(
        scene: threeAcross,
        beats: [(1.0, .cue(.command("move-window right"))), (1.0, .coverHead),
                (1.0, .moveColumn(ColumnId(91), to: 2)),
                (1.0, .widthPreset(2, column: ColumnId(91))),
                (2.2, .cue(nil)),
                (3.2, .moveColumn(ColumnId(91), to: 0)),
                (3.2, .widthPreset(0, column: ColumnId(91)))],
        period: 5.2)

    static let focusTravel = Take(scene: fourColumns,
                                  beats: [(0.8, .focusRight), (1.6, .focusRight),
                                          (2.4, .focusRight), (3.4, .focus(fourColumnsFirst))],
                                  period: 4.4)

    /// The pointer parked on bare desktop, where vanishing reads as vanishing rather than as lost in the
    /// furniture.
    public static let barePointer = Scene(
        columns: [
            MockColumn(id: ColumnId(51), windows: [window(51, .notes)], widthPreset: 0),
            MockColumn(id: ColumnId(52), windows: [window(52, .browser)], widthPreset: 0),
        ],
        focus: WindowId(51),
        pointer: MockPointer(at: .spot(x: 0.86, y: 0.56)))

    static let pointerHides = Take(
        scene: barePointer,
        beats: [(1.0, .cue(.command("focus right"))), (1.0, .focusRight), (1.0, .hidePointer(true)),
                (2.1, .cue(nil)),
                (2.8, .pointer(.spot(x: 0.79, y: 0.51), over: handTravel)),
                (2.8, .hidePointer(false)),
                (4.2, .focus(WindowId(51))),
                (4.2, .pointer(.spot(x: 0.86, y: 0.56), over: handTravel))],
        period: 5.6)

    /// The pointer never moves: a trackpad scroll moves the strip, not the cursor.
    public static let scrolled = Scene(
        columns: longStrip.columns, focus: longStripFirst,
        pointer: MockPointer(at: .spot(x: 0.5, y: 0.62)))

    /// The resting frame is held a full second: where the strip stops is the difference between the
    /// live rungs.
    static let trackpadSwipe = Take(
        scene: scrolled,
        beats: [(0.6, .cue(.swipe(.right))),
                (0.9, .scrub(screens: 1.25, over: 0.8)),
                (1.7, .lift), (1.7, .cue(nil)),
                (2.3, .flushMark(.left)),
                (2.7, .flushMark(nil)),
                (3.9, .scrub(screens: -1.25, over: 0.7)),
                (4.6, .lift)],
        period: 6.0)

    /// Explicit widths rather than the draft's ladder: a detent is a distance to the screen's edge, and
    /// two presets may already fill it, leaving nothing to compare the catch against.
    public static let detentPair = Scene(
        columns: [
            MockColumn(id: ColumnId(71), windows: [window(71, .editor)],
                       widthOverride: .proportion(0.35)),
            MockColumn(id: ColumnId(72), windows: [window(72, .browser)],
                       widthOverride: .proportion(0.27)),
        ],
        focus: WindowId(71))

    /// A percentage of the working width. The badge is spelled from it as `30%` rather than `30.0%`, and
    /// `CueTests` checks every cue re-emits unchanged.
    static let growStep: Double = 30
    static var growCue: Cue { .command("grow \(Int(growStep))%") }

    public static let dragPair = Scene(
        columns: [
            MockColumn(id: ColumnId(71), windows: [window(71, .editor)], widthPreset: 0),
            MockColumn(id: ColumnId(72), windows: [window(72, .browser)], widthPreset: 1),
        ],
        focus: WindowId(71),
        pointer: MockPointer(at: .inside(WindowId(71), x: 1, y: PreviewModel.dragGrip),
                             shape: .resizeEW))

    /// Wide throughout: a lens moving while what it frames changes size is two motions nobody can read.
    /// The hand is aimed exactly at the grip, or the cursor pops sideways on the press. Under `on` the
    /// width is adopted, so the rung is restored during the walk back.
    static let handResize = Take(
        scene: dragPair,
        beats: [(0.4, .press(true)),
                (0.5, .dragEdge(by: .percent(30), over: 0.65)),
                (1.15, .release), (1.15, .press(false)),
                (2.7, .widthPreset(0, column: ColumnId(71))),
                (2.7, .cursor(.arrow)),
                (2.7, .pointer(.inside(WindowId(71), x: 1, y: PreviewModel.dragGrip), over: 0.45)),
                // Back on the handle, so the loop wraps on the cursor it started with.
                (3.15, .cursor(.resizeEW))],
        period: 3.7)

    /// The edge is a step and a quarter away, so the first press takes its whole delta and the second
    /// is caught a quarter in.
    static let growDetent = Take(
        scene: detentPair,
        beats: [(0.8, .cue(growCue)), (0.8, .grow(.percent(growStep))),
                (1.9, .cue(nil)),
                (2.4, .cue(growCue)), (2.4, .grow(.percent(growStep))),
                (2.4, .flushMark(.right)),
                (3.5, .cue(nil)),
                (4.2, .flushMark(nil)),
                (4.6, .widthOverride(.proportion(0.35), column: ColumnId(71)))],
        period: 5.8)
}
