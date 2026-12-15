import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineFocusTests {

    @Test func horizontalFocusScrollAnimatesAcrossColumns() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        #expect(s.world.focusedWindow == WindowId(3))
        #expect(s.viewport.offset.current == 2000)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
        #expect(s.motion.isTransitioning)
        #expect(s.motion.isCovered(on: s.monitors.focused) == false)
        #expect(s.viewport.offset.target == 1000)
        #expect(s.viewport.offset.current == 2000)
        // w2 and w3 swept, and w1 as the shoulder.
        #expect(Set(EngineFix.capturedIds(in: fx)) == Set([WindowId(1), WindowId(2), WindowId(3)]))
        #expect(!EngineFix.hasEffect(fx) { if case .setFrame = $0 { return true }; return false })
        #expect(!EngineFix.hasEffect(fx) { if case .beginTransition = $0 { return true }; return false })

        let (done, _) = EngineFix.drive(s)
        #expect(done.motion.isTransitioning == false)
        #expect(EngineFix.approxScalar(done.viewport.offset.current, 1000))
    }

    @Test func focusWithNoViewportMotionIsASnap() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(s.motion.isTransitioning == false)
        #expect(s.viewport.offset.velocity == 0)
        #expect(s.viewport.offset.current == s.viewport.offset.target)
        #expect(EngineFix.capturedIds(in: fx).isEmpty)
    }

    @Test func horizontalFocusAtEdgeIsNoOp() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1))])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.focus(.right)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.isEmpty)
    }

    @Test func verticalFocusMovesWithinColumnWithoutScrolling() {
        let world = { () -> World in
            var w = World()
            w.insert(EngineFix.snapshot(1)); w.insert(EngineFix.snapshot(2))
            w.setFocus(WindowId(1))
            return w
        }()
        let layout = Layout(columns: [ColumnLayout(id: ColumnId(1), windowIds: [WindowId(1), WindowId(2)])])
        var state = State(world: world, layout: layout, motion: Motion(), config: Config())
        state.setMonitors([MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame)])

        let (s, fx) = Engine.reduce(state, .command(.focus(.down)))
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
        #expect(fx.contains(.raise(WindowId(2))))
        #expect(s.viewport.offset.current == 0)
        #expect(!fx.contains { if case .setFrame = $0 { return true }; return false })
    }

    @Test func focusWithNothingFocusedTakesTheFirstWindow() {
        var world = World()
        world.insert(EngineFix.snapshot(1)); world.insert(EngineFix.snapshot(2))
        var state = State(world: world, layout: Layout(), motion: Motion(), config: Config())
        state.setMonitors([MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame)])

        let (s, fx) = Engine.reduce(state, .command(.focus(.right)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func centerColumnScrollsFocusedColumnToCenter() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(s.motion.isTransitioning == false)
        #expect(s.viewport.offset.current == 0)

        // −(1000 − 500)/2
        let (c, fx) = Engine.reduce(s, .command(.centerColumn))
        #expect(c.motion.isTransitioning)
        #expect(c.viewport.offset.target == -250)
        #expect(c.viewport.offset.current == 0)
        #expect(!EngineFix.capturedIds(in: fx).isEmpty)
        #expect(!fx.contains(.focus(WindowId(1))))

        let (done, _) = EngineFix.drive(c)
        #expect(done.motion.isTransitioning == false)
        #expect(EngineFix.approxScalar(done.viewport.offset.current, -250))
    }

    @Test func externalFocusRevealsUnderACoverWithoutEmittingFocus() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(s.motion.isTransitioning)
        #expect(s.viewport.offset.target == 0)
        #expect(s.viewport.offset.current == 500)
        #expect(!fx.contains(.focus(WindowId(1))))
        #expect(fx.contains { if case .capture = $0 { return true }; return false })
        #expect(EngineFix.settle(s, fx).viewport.offset.current == 0)
    }

    /// macOS's order when the focused window closes: the app hands key status to a survivor before it
    /// destroys the closing element, so the focus report arrives ahead of the destroy.
    @Test func aFocusBackfilledAheadOfTheDestroyLeavesTheCloseInMotion() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        #expect(s.viewport.offset.current == 1000)

        var fx: [Effect]
        (s, fx) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        var pending = fx
        #expect(s.motion.isTransitioning)
        #expect(s.viewport.offset.current == 1000)

        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        pending += fx
        #expect(s.motion.isTransitioning, "the close rides the session it found open")
        #expect(s.viewport.offset.target == 0)
        #expect(s.viewport.offset.current == 1000, "and still nothing has jumped")
        #expect(EngineFix.settle(s, pending).viewport.offset.current == 0)
    }

    @Test func externalFocusToNilJustClearsFocus() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1))])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .focusChanged(nil, origin: .system))
        #expect(s.world.focusedWindow == nil)
        #expect(fx.isEmpty)
    }

}
