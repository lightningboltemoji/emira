import Foundation
import Testing
@testable import EmiraCore

@Suite struct EnginePointerTests {

    static let hiding = Config(widthPresets: PresetCycle([.proportion(1.0)]), hidesCursor: true)

    static func world() -> State {
        EngineFix.world(3, config: hiding)
    }

    @Test func aCommandThatMovesTheDesktopHidesThePointer() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(effects.first == .setCursorHidden(true))
        #expect(next.pointer.isCursorHidden)
    }

    /// The most common keystroke, and one a rule drawn around window movement would miss.
    @Test func aFocusThatScrollsNothingStillHidesThePointer() {
        var s = EngineFix.world(2, config: Config(widthPresets: PresetCycle([.proportion(0.5)]),
                                                  transitionMode: .off, hidesCursor: true))
        s = EngineFix.settle(Engine.reduce(s, .pointerWoke).0)

        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(effects.first == .setCursorHidden(true))
        #expect(effects.contains { if case .focus = $0 { true } else { false } })
        #expect(!effects.contains { if case .setFrame = $0 { true } else { false } },
                "the fixture should be a layout where nothing moves")
        #expect(next.pointer.isCursorHidden)
    }

    /// The pointer has to be gone before the first window moves under it.
    @Test func theHideComesBeforeEverythingElseInTheBatch() {
        let s = Self.world()
        let (_, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(effects.count > 1, "a focus across full-width columns should also do something")
        #expect(effects.dropFirst().allSatisfy { $0 != .setCursorHidden(true) })
    }

    /// `CGDisplayHideCursor` counts, so a second hide would outlast the first show.
    @Test func aSecondCommandDoesNotHideAgain() {
        var s = Self.world()
        let (afterFirst, first) = Engine.reduce(s, .command(.focus(.left)))
        #expect(first.contains(.setCursorHidden(true)))
        s = EngineFix.settle(afterFirst, first)
        #expect(s.pointer.isCursorHidden)

        let (next, second) = Engine.reduce(s, .command(.focus(.right)))
        #expect(!second.contains(.setCursorHidden(true)))
        #expect(next.pointer.isCursorHidden)
    }

    @Test func theMotionThatEndsAHideShowsThePointer() {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        let s = EngineFix.settle(hidden, effects)

        let (next, out) = Engine.reduce(s, .pointerWoke)
        #expect(out == [.setCursorHidden(false)])
        #expect(!next.pointer.isCursorHidden)
    }

    @Test func aWakeWithNothingHiddenChangesNothing() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .pointerWoke)
        #expect(effects.isEmpty)
        #expect(!next.pointer.isCursorHidden)
    }

    /// The gate is a command that emitted something, not one that moved a window.
    @Test func aSpawnHidesThePointerLikeAnyOtherCommandThatDidSomething() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .command(.exec("true")))
        #expect(effects == [.setCursorHidden(true), .exec("true")])
        #expect(next.pointer.isCursorHidden)
    }

    @Test func aReadHidesNothing() {
        let s = Self.world()
        for read in [Command.debug(.state), .watch(.desktop)] {
            let (next, effects) = Engine.reduce(s, .command(read))
            #expect(effects.isEmpty, "\(read)")
            #expect(!next.pointer.isCursorHidden)
        }
    }

    @Test func aWindowArrivingByItselfHidesNothing() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(9)))
        #expect(!effects.contains(.setCursorHidden(true)))
        #expect(!next.pointer.isCursorHidden)
    }

    @Test func aSystemFocusReportHidesNothing() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        #expect(!effects.contains(.setCursorHidden(true)))
        #expect(!next.pointer.isCursorHidden)
    }

    @Test func aHoveredFocusHidesNothing() throws {
        var s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                                  focusFollowsMouse: true, hidesCursor: true))
        let target = try #require(s.world.tiledWindowIds.first)
        s = EngineFix.settle(Engine.reduce(s, .command(.focus(.right))).0)
        s = EngineFix.settle(Engine.reduce(s, .pointerWoke).0)

        let (next, effects) = Engine.reduce(s, .pointerEntered(target))
        #expect(next.world.focusedWindow == target, "the hover still moves focus")
        #expect(!effects.contains(.setCursorHidden(true)))
        #expect(!next.pointer.isCursorHidden)
    }

    @Test func aCommandThatChangesNothingHidesNothing() {
        var s = Self.world()
        for _ in 0..<3 {
            let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
            s = EngineFix.settle(next, effects)
        }
        s = EngineFix.settle(Engine.reduce(s, .pointerWoke).0)
        #expect(!s.pointer.isCursorHidden)

        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(effects.isEmpty)
        #expect(!next.pointer.isCursorHidden)
    }

    @Test func withTheSettingOffNothingIsEmitted() {
        let s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(1.0)])))
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(!effects.contains(.setCursorHidden(true)))
        #expect(!next.pointer.isCursorHidden)
        #expect(Engine.reduce(next, .pointerWoke).1.isEmpty)
    }

    /// No public API reports cursor visibility, so the dump is the only way to see it.
    @Test func theHiddenPointerIsInTheStateDump() throws {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        let s = EngineFix.settle(hidden, effects)
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        #expect(json.contains("\"isCursorHidden\":true"))
    }

    // Activation

    @Test func anActivationReassertsAHideThatIsStillWanted() {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        let s = EngineFix.settle(hidden, effects)
        #expect(s.pointer.isCursorHidden)

        let (next, reasserted) = Engine.reduce(s, .appActivated)
        #expect(reasserted == [.setCursorHidden(true)])
        #expect(next.pointer.isCursorHidden)
        #expect(next == s, "a re-assertion restores the world's state, it does not advance it")
    }

    @Test func everyActivationReassertsWhileTheHideIsOwed() {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        var s = EngineFix.settle(hidden, effects)

        for _ in 0..<4 {
            let (next, reasserted) = Engine.reduce(s, .appActivated)
            #expect(reasserted == [.setCursorHidden(true)])
            s = next
        }
        #expect(s.pointer.isCursorHidden)
    }

    @Test func anActivationWithNothingHiddenEmitsNothing() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .appActivated)
        #expect(effects.isEmpty)
        #expect(!next.pointer.isCursorHidden)
    }

    @Test func theWakeStillEndsAReassertedHide() {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        var s = EngineFix.settle(hidden, effects)
        s = Engine.reduce(s, .appActivated).0

        let (next, woken) = Engine.reduce(s, .pointerWoke)
        #expect(woken == [.setCursorHidden(false)])
        #expect(!next.pointer.isCursorHidden)
        #expect(Engine.reduce(next, .appActivated).1.isEmpty)
    }

    @Test func withTheSettingOffAnActivationIsFree() {
        let s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(1.0)])))
        #expect(Engine.reduce(s, .appActivated).1.isEmpty)
    }

    // The setting withdrawn under a hidden pointer

    /// The shell stops watching for motion once the setting is off, so nothing else would ever show the
    /// pointer.
    @Test func turningTheSettingOffShowsAPointerItHadHidden() {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        var s = EngineFix.settle(hidden, effects)
        #expect(s.pointer.isCursorHidden)

        var off = s.config
        off.hidesCursor = false
        let (next, out) = Engine.reduce(s, .configChanged(off))
        #expect(out.contains(.setCursorHidden(false)))
        #expect(!next.pointer.isCursorHidden)

        s = next
        #expect(!Engine.reduce(s, .configChanged(off)).1.contains(.setCursorHidden(false)))
    }

    /// The payout keys on the state rather than on a reload, so a setting lowered any way is paid off
    /// by the next event.
    @Test func anyEventFindsTheWithdrawnHidePaidOff() {
        let (hidden, effects) = Engine.reduce(Self.world(), .command(.focus(.left)))
        var s = EngineFix.settle(hidden, effects)
        s.config.hidesCursor = false        // as the clamp leaves it, with no event of its own

        let (next, out) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(out.contains(.setCursorHidden(false)))
        #expect(!next.pointer.isCursorHidden)
    }
}

@Suite struct EngineHoverTests {

    static let hovering = Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                 focusFollowsMouse: true, transitionMode: .off)

    static func world() -> State {
        EngineFix.world(3, config: hovering)
    }

    // The hit test

    @Test func aPointInsideAnOnScreenWindowFindsIt() throws {
        let s = Self.world()
        let visible = try #require(s.world.placedOnScreen.sorted().first)
        let frame = try #require(s.world.windows[visible]?.frame)
        #expect(s.world.window(at: frame.center) == visible)
    }

    @Test func aPointOverNothingFindsNothing() {
        let s = Self.world()
        #expect(s.world.window(at: Point(x: -5000, y: -5000)) == nil)
    }

    /// The nub sits under a hot corner, where a stray sweep would otherwise switch workspaces.
    @Test func aParkedNubIsNotHoverable() throws {
        let s = Self.world()
        let parked = try #require(s.world.tiledWindowIds.first { !s.world.placedOnScreen.contains($0) })
        let nub = try #require(s.world.windows[parked]?.frame)
        #expect(s.world.window(at: nub.center) != parked)
    }

    /// Its last frame is still in `World`.
    @Test func aMinimizedWindowIsNotHoverable() throws {
        var s = EngineFix.world(2, config: Self.hovering)
        let frame = try #require(s.world.windows[WindowId(1)]?.frame)
        s = EngineFix.settle(Engine.reduce(s, .windowMinimized(WindowId(1))).0)
        #expect(s.world.window(at: frame.center) != WindowId(1))
    }

    @Test func aFloatOverAColumnWins() throws {
        var s = Self.world()
        let tiled = try #require(s.world.placedOnScreen.sorted().first)
        let frame = try #require(s.world.windows[tiled]?.frame)
        let float = EngineFix.snapshot(99, role: .dialog, frame: frame)
        s = EngineFix.settle(Engine.reduce(s, .windowCreated(float)).0)

        #expect(s.world.isFloating(WindowId(99)))
        #expect(s.world.window(at: frame.center) == WindowId(99))
    }

    /// The last to open is in front, whatever order the ids run in.
    @Test func theFrontmostOfTwoOverlappingFloatsWins() throws {
        var s = Self.world()
        let tiled = try #require(s.world.placedOnScreen.sorted().first)
        let frame = try #require(s.world.windows[tiled]?.frame)
        for raw in [UInt64(98), 97, 99] {
            let float = EngineFix.snapshot(raw, role: .dialog, frame: frame)
            s = EngineFix.settle(Engine.reduce(s, .windowCreated(float)).0)
        }
        #expect(s.world.window(at: frame.center) == WindowId(99))
    }

    /// Nothing has focused them, so they tie, and a dictionary's order is no order.
    @Test func twoUnfocusedOverlappingFloatsResolveToTheSameOneEveryTime() {
        let frame = Rect(x: 100, y: 100, width: 400, height: 300)
        var world = World()
        for raw in [UInt64(98), 97, 99] {
            world.insert(EngineFix.snapshot(raw, role: .dialog, frame: frame))
        }
        #expect(world.window(at: frame.center) == WindowId(97))
    }

    // The crossing, reduced

    @Test func aCrossingMovesFocusAndRevealsIt() throws {
        var s = Self.world()
        let target = try #require(s.world.tiledWindowIds.first)
        s = EngineFix.settle(Engine.reduce(s, .command(.focus(.right))).0)
        #expect(s.world.focusedWindow != target)

        let (next, effects) = Engine.reduce(s, .pointerEntered(target))
        #expect(next.world.focusedWindow == target)
        #expect(effects.contains(.focus(target)))
    }

    @Test func aCrossingIntoTheFocusedWindowChangesNothing() throws {
        let s = Self.world()
        let focused = try #require(s.world.focusedWindow)
        let (next, effects) = Engine.reduce(s, .pointerEntered(focused))
        #expect(effects.isEmpty)
        #expect(next.world.focusedWindow == focused)
    }

    @Test func aCrossingIntoAFloatScrollsNothing() throws {
        var s = Self.world()
        let frame = Rect(x: 100, y: 100, width: 300, height: 200)
        s = EngineFix.settle(Engine.reduce(s, .windowCreated(
            EngineFix.snapshot(99, role: .dialog, frame: frame))).0)
        let (entered, placing) = Engine.reduce(s, .pointerEntered(try #require(s.world.tiledWindowIds.first)))
        s = EngineFix.settle(entered, placing)
        let offset = s.viewport.offset.current

        let (next, effects) = Engine.reduce(s, .pointerEntered(WindowId(99)))
        // The tarp is re-sent because the key window's shadow moved.
        #expect(effects.filter { if case .setTarp = $0 { false } else { true } } == [.focus(WindowId(99))])
        #expect(next.viewport.offset.current == offset)
    }

    @Test func withTheSettingOffACrossingChangesNothing() throws {
        var s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                                  transitionMode: .off))
        let target = try #require(s.world.tiledWindowIds.first)
        s = EngineFix.settle(Engine.reduce(s, .command(.focus(.right))).0)

        let (next, effects) = Engine.reduce(s, .pointerEntered(target))
        #expect(effects.isEmpty)
        #expect(next.world.focusedWindow != target)
    }

    /// It closed between the shell's hit test and the pump.
    @Test func aCrossingIntoAWindowThatIsGoneIsANoOp() {
        let s = Self.world()
        let (next, effects) = Engine.reduce(s, .pointerEntered(WindowId(4242)))
        #expect(effects.isEmpty)
        #expect(next.world.focusedWindow == s.world.focusedWindow)
    }
}
