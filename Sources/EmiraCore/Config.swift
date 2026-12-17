import Foundation
import EmiraMotion

public enum TransitionMode: String, Sendable, Equatable, Codable, CaseIterable {
    case off
    case snap
    case smooth

    public var covers: Bool { self != .off }
    public var animates: Bool { self == .smooth }
}

public enum WorkspaceSwitch: String, Sendable, Equatable, Codable, CaseIterable {
    case slide
    case pinch
}

public enum CoverMode: String, Sendable, Equatable, Codable, CaseIterable {
    case exact
    case immediate
    case immediateFresh = "immediate-fresh"

    /// Whether a kept still may stand in for a window's own.
    public var standsIn: Bool { self != .exact }
    public var refreshes: Bool { self == .immediateFresh }
}

/// Even `ignore` honours focus onto a window emira doesn't place: emira has no opinion on where a float
/// sits, and at this layer a dialog taking focus is the same notification as a Cmd-Tab.
public enum SystemFocusEvents: String, Sendable, Equatable, Codable, CaseIterable {
    case respect
    /// Only a window already on screen, so nothing an app does to itself can move the viewport.
    case onScreen = "on-screen"
    /// Only a window emira doesn't place: Cmd-Tab and a click on a tiled window both bounce back.
    case ignore
}

/// `lazy` is nearly inert in emira: a column is most of the screen, so the pointer is usually already
/// inside it. `exceptHover` refuses on the source instead, skipping only a focus the pointer caused.
public enum MouseFollowsFocus: String, Sendable, Equatable, Codable, CaseIterable {
    case off
    case lazy
    case exceptHover = "except-hover"
    case force

    /// `pointerCaused` comes from the event, not `FocusOrigin`: a hovered focus's echo comes home
    /// `.ours`, as a commanded one's does.
    public func warps(pointerCaused: Bool) -> Bool {
        switch self {
        case .off:          return false
        case .exceptHover:  return !pointerCaused
        case .lazy, .force: return true
        }
    }

    /// Read by the shell, which alone knows where the pointer is. `exceptHover` centres like `force`:
    /// it has already refused on the source.
    public var recentres: Bool { self == .force || self == .exceptHover }
}

public enum TrackpadScrollMode: String, Sendable, Equatable, Codable, CaseIterable {
    case off
    case magnet
    case free

    public var isLive: Bool { self != .off }
}

/// `standard` is the default: it's what a scrollbar does, and nobody has asked emira to invert anything.
public enum TrackpadScrollDirection: String, Sendable, Equatable, Codable, CaseIterable {
    case standard
    case natural

    /// Applied in the one conversion from travel to points, so the lift's velocity flips with it.
    public var sign: Double { self == .natural ? -1 : 1 }
}

public enum GuideContent: String, Sendable, Equatable, Codable, CaseIterable {
    /// Each window's last still, kept from a cover at no capture of its own; its app's icon where it
    /// has none.
    case stills
    case icons
}

public enum GuidePosition: String, Sendable, Equatable, Codable, CaseIterable {
    case topLeft = "top-left", topCenter = "top-center", topRight = "top-right"
    case centerLeft = "center-left", center, centerRight = "center-right"
    case bottomLeft = "bottom-left", bottomCenter = "bottom-center", bottomRight = "bottom-right"

    /// Fractions of the free space along each axis.
    public var fractions: (x: Double, y: Double) {
        switch self {
        case .topLeft:      return (0, 0)
        case .topCenter:    return (0.5, 0)
        case .topRight:     return (1, 0)
        case .centerLeft:   return (0, 0.5)
        case .center:       return (0.5, 0.5)
        case .centerRight:  return (1, 0.5)
        case .bottomLeft:   return (0, 1)
        case .bottomCenter: return (0.5, 1)
        case .bottomRight:  return (1, 1)
        }
    }
}

public protocol GuideTable: Sendable {
    var enabled: Bool { get set }
    var position: GuidePosition { get set }
    /// The most of the working width it may take, as a fraction.
    var width: Double { get set }
    var gap: Double { get set }
    var duration: Double { get set }
}

/// `[guide]` itself holds nothing: two guides can't share a position, and once position is per guide,
/// splitting the rest across two levels is arbitrary.
public struct GuideSettings: Sendable, Equatable, Codable {
    public var preview: PreviewGuideSettings
    public var names: NamesGuideSettings

    public init(preview: PreviewGuideSettings = PreviewGuideSettings(),
                names: NamesGuideSettings = NamesGuideSettings()) {
        self.preview = preview
        self.names = names
    }

    public func table(of style: GuideStyle) -> any GuideTable {
        switch style {
        case .preview: return preview
        case .names:   return names
        }
    }

    /// In drawing order.
    public var enabledStyles: [GuideStyle] { GuideStyle.allCases.filter { table(of: $0).enabled } }
}

/// No `span`: a row of text has no scale to divide, and `maxColumns` does its job.
public struct NamesGuideSettings: GuideTable, Sendable, Equatable, Codable {
    public var enabled: Bool
    public var position: GuidePosition
    /// A ceiling on the row's natural width, clamped to one working area less the `gap`.
    public var width: Double
    public var gap: Double
    public var duration: Double
    /// The guide's only length: every padding and gap in it is a fraction of this.
    public var fontSize: Double
    public var lowercase: Bool
    /// `0` is the whole strip.
    public var maxColumns: Int

    public init(enabled: Bool = false, position: GuidePosition = .topCenter, width: Double = 1,
                gap: Double = 24, duration: Double = 0.7, fontSize: Double = 12,
                lowercase: Bool = true, maxColumns: Int = 0) {
        self.enabled = enabled
        self.position = position
        self.width = width
        self.gap = gap
        self.duration = duration
        self.fontSize = fontSize
        self.lowercase = lowercase
        self.maxColumns = maxColumns
    }
}

/// The reducer reads only `enabled`, which decides whether a focus ring exists; the rest is the
/// shell's.
public struct PreviewGuideSettings: GuideTable, Sendable, Equatable, Codable {
    public var enabled: Bool
    public var content: GuideContent
    public var position: GuidePosition
    /// Reached at the full `span`. The height is derived: one desktop at the scale.
    public var width: Double
    public var span: Double
    public var gap: Double
    public var duration: Double

    public init(enabled: Bool = false, content: GuideContent = .stills,
                position: GuidePosition = .topRight, width: Double = 0.2,
                span: Double = 3, gap: Double = 24, duration: Double = 0.7) {
        self.enabled = enabled
        self.content = content
        self.position = position
        self.width = width
        self.span = span
        self.gap = gap
        self.duration = duration
    }

    /// Guide points per strip point, clamped so the ribbon never outgrows one working area: the
    /// schema's bounds are floors only.
    public var scale: Double {
        guard span > 0 else { return 0 }
        return min(min(width, 1) / span, 1)
    }
}

public struct Config: Sendable, Equatable, Codable {
    public var defaultLayout: Layout.Kind
    public var widthPresets: PresetCycle
    /// `cycleHeight` runs auto → first → … → last → auto, an auto window sharing what the column has
    /// left with the other autos.
    public var heightPresets: PresetCycle
    public var columnGap: Double
    public var windowGap: Double
    public var outerGaps: EdgeInsets
    public var scrollSpring: SpringParams
    public var resizeSpring: SpringParams
    /// Never copied into a live animator, so a reload reaches the next edit, not one in flight.
    public var moveSpring: SpringParams
    /// Its `1/ω` is the throw horizon, since a lift aims at `current + v/ω`. It shapes `free` alone:
    /// `magnet` uses the projection only to choose a column edge, and travels under `scrollSpring`.
    public var glideSpring: SpringParams
    public var centerFocusedColumn: Bool
    public var fullscreenWhenAlone: Bool
    /// Stateless: being in the notch is what a second press reads.
    public var resizeDetent: Bool
    public var interactiveResize: Bool
    public var systemFocusEvents: SystemFocusEvents
    public var focusFollowsMouse: Bool
    /// Above 1 is clamped in the reducer, since a schema bound has a floor and no ceiling.
    public var unfocusedOpacity: Double
    public var unfocusedBlur: Double
    public var windowAnimation: WindowAnimation
    /// Only under `transition = smooth`: `snap` has nothing to animate, and `off` no cover.
    public var workspaceSwitch: WorkspaceSwitch
    public var pinch: PinchSettings
    public var coverMode: CoverMode
    public var motionBlur: MotionBlur
    public var transitionMode: TransitionMode
    public var holdTimeout: Double
    /// Any command that emitted an effect hides the pointer, `exec` included: the rule is about the hand
    /// being on the keyboard. One that changed nothing doesn't, or a no-op would cost a mouse jiggle.
    public var hidesCursor: Bool
    public var mouseFollowsFocus: MouseFollowsFocus
    public var trackpadScroll: TrackpadScrollMode
    public var trackpadScrollDirection: TrackpadScrollDirection
    public var guide: GuideSettings
    public var keys: [KeyBinding]
    /// In file order, which is precedence: a later match wins.
    public var windowRules: [WindowRule]
    /// Read only through `on(display:)`, so the fields above stay `[layout]`'s.
    public var displays: [DisplayRule]
    /// Read only through `drawer(named:)`, for `displays`' reason.
    public var drawers: DrawerSettings
    public var drawerRules: [DrawerRule]

    public init(
        defaultLayout: Layout.Kind = .strip,
        widthPresets: PresetCycle = .defaultWidths,
        heightPresets: PresetCycle = .defaultHeights,
        columnGap: Double = 0,
        windowGap: Double = 0,
        outerGaps: EdgeInsets = .zero,
        scrollSpring: SpringParams = .smooth,
        resizeSpring: SpringParams = .smooth,
        moveSpring: SpringParams = .smooth,
        // ω = 10, so a glide settles inside `holdTimeout` at any flick speed. Spelled as stiffness
        // for `.smooth`'s reason.
        glideSpring: SpringParams = SpringParams(stiffness: 100, dampingRatio: 1),
        centerFocusedColumn: Bool = false,
        fullscreenWhenAlone: Bool = true,
        resizeDetent: Bool = false,
        interactiveResize: Bool = true,
        systemFocusEvents: SystemFocusEvents = .respect,
        focusFollowsMouse: Bool = false,
        unfocusedOpacity: Double = 1,
        unfocusedBlur: Double = 0,
        windowAnimation: WindowAnimation = .stretch,
        workspaceSwitch: WorkspaceSwitch = .slide,
        pinch: PinchSettings = PinchSettings(),
        coverMode: CoverMode = .exact,
        motionBlur: MotionBlur = MotionBlur(),
        transitionMode: TransitionMode = .smooth,
        holdTimeout: Double = 1.0,
        hidesCursor: Bool = false,
        mouseFollowsFocus: MouseFollowsFocus = .off,
        trackpadScroll: TrackpadScrollMode = .off,
        trackpadScrollDirection: TrackpadScrollDirection = .standard,
        guide: GuideSettings = GuideSettings(),
        keys: [KeyBinding] = [],
        windowRules: [WindowRule] = [],
        displays: [DisplayRule] = [],
        drawers: DrawerSettings = DrawerSettings(),
        drawerRules: [DrawerRule] = []
    ) {
        self.defaultLayout = defaultLayout
        self.widthPresets = widthPresets
        self.heightPresets = heightPresets
        self.columnGap = columnGap
        self.windowGap = windowGap
        self.outerGaps = outerGaps
        self.scrollSpring = scrollSpring
        self.resizeSpring = resizeSpring
        self.moveSpring = moveSpring
        self.glideSpring = glideSpring
        self.centerFocusedColumn = centerFocusedColumn
        self.fullscreenWhenAlone = fullscreenWhenAlone
        self.resizeDetent = resizeDetent
        self.interactiveResize = interactiveResize
        self.systemFocusEvents = systemFocusEvents
        self.focusFollowsMouse = focusFollowsMouse
        self.unfocusedOpacity = unfocusedOpacity
        self.unfocusedBlur = unfocusedBlur
        self.windowAnimation = windowAnimation
        self.workspaceSwitch = workspaceSwitch
        self.pinch = pinch
        self.coverMode = coverMode
        self.motionBlur = motionBlur
        self.transitionMode = transitionMode
        self.holdTimeout = holdTimeout
        self.hidesCursor = hidesCursor
        self.mouseFollowsFocus = mouseFollowsFocus
        self.trackpadScroll = trackpadScroll
        self.trackpadScrollDirection = trackpadScrollDirection
        self.guide = guide
        self.keys = keys
        self.windowRules = windowRules
        self.displays = displays
        self.drawers = drawers
        self.drawerRules = drawerRules
    }
}

// Here rather than beside `LayoutMetrics`, so layout, which takes numbers, never names `Config`.

extension LayoutMetrics {
    /// `display` nil is `[layout]` as written.
    public init(config: Config,
                display: String?,
                workingArea: Rect,
                heightSelections: [WindowId: Int] = [:],
                heightOverrides: [WindowId: PresetSize] = [:],
                corrections: [WindowId: SizeCorrection] = [:],
                parkFloors: [WindowId: Double] = [:],
                parkingLot: ParkingLot? = nil,
                pins: [PinSide: PinBand] = [:],
                neighbourhood: Neighbourhood? = nil,
                fullScreen: Set<WindowId> = []) {
        let config = display.map(config.on(display:)) ?? config
        self.init(workingArea: workingArea,
                  widthPresets: config.widthPresets,
                  heightPresets: config.heightPresets,
                  heightSelections: heightSelections,
                  heightOverrides: heightOverrides,
                  columnGap: config.columnGap,
                  windowGap: config.windowGap,
                  outerGaps: config.outerGaps,
                  corrections: corrections,
                  parkFloors: parkFloors,
                  parkingLot: parkingLot,
                  pins: pins,
                  neighbourhood: neighbourhood,
                  fullScreen: fullScreen)
    }
}
