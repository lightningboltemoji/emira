import Testing
import EmiraConfig
import EmiraCore
import EmiraMotion
@testable import EmiraSettings

@Suite struct ArrivalTests {

    static let area = PreviewModelTests.workingArea

    /// The three ways the window trip can land: on springs, all at once, and with no cover.
    enum Rung: CaseIterable {
        case slides, snaps, uncovered
    }

    static func config(_ rung: Rung = .slides, cover: CoverMode = .exact) -> Config {
        var config = Config()
        config.snapAll = rung == .snaps
        config.coverMode = rung == .uncovered ? .off : cover
        return config
    }

    static func played(_ key: String, _ config: Config, from: Double, to: Double)
        throws -> (PreviewMotion, PreviewState) {
        let take = try #require(Catalog.take(for: key, config: config))
        var motion = PreviewMotion()
        motion.snap(to: PreviewModel.state(of: take, at: from, config: config, workingArea: area))
        let after = PreviewModel.state(of: take, at: to, config: config, workingArea: area)
        motion.retarget(to: after, springs: PreviewSprings(config),
                        landing: PreviewLanding(config), head: after.head)
        return (motion, after)
    }

    // `animation.snap-all`, and `animation.cover = off`

    @Test func theThreeRungsAreThreeDifferentPictures() throws {
        // Sampled a frame or two in: on the first frame every rung reproduces the old layout exactly.
        func firstFrame(_ rung: Rung) throws -> [WindowId: Rect] {
            var (motion, state) = try Self.played("animation.snap-all", Self.config(rung),
                                                  from: 1.0, to: 1.3)
            motion.advance(by: 0.05)
            return motion.frames(of: state)
        }
        let smooth = try firstFrame(.slides)
        let snap = try firstFrame(.snaps)
        let off = try firstFrame(.uncovered)

        #expect(smooth != snap)
        #expect(off != snap)
        #expect(smooth != off)
    }

    @Test func snapChangesEveryFrameAtOnce() throws {
        let (motion, state) = try Self.played("animation.snap-all", Self.config(.snaps),
                                              from: 1.0, to: 1.3)
        #expect(motion.frames(of: state) == state.frames)
        #expect(motion.isSettled())
    }

    @Test func offLeavesTheStripGenuinelyHalfArranged() throws {
        var (motion, state) = try Self.played("animation.snap-all", Self.config(.uncovered),
                                              from: 1.0, to: 1.3)
        #expect(motion.frames(of: state) != state.frames)
        #expect(!motion.isSettled())

        motion.advance(by: 0.1)
        let mid = motion.frames(of: state)
        let arrived = mid.filter { state.frames[$0.key] == $0.value }.count
        #expect(arrived > 0 && arrived < mid.count)

        motion.advance(by: PreviewMotion.stagger.last! + 0.01)
        #expect(motion.frames(of: state) == state.frames)
        #expect(motion.isSettled())
    }

    @Test func theStaggerIsFixedAndIdenticalEveryLoop() throws {
        // It has to read as latency, and latency that reshuffles reads as noise.
        func order() throws -> [WindowId] {
            var (motion, state) = try Self.played("animation.snap-all", Self.config(.uncovered),
                                                  from: 1.0, to: 1.3)
            var landed: [WindowId] = []
            for _ in 0..<40 {
                motion.advance(by: 0.01)
                let frames = motion.frames(of: state)
                for (id, frame) in frames where frame == state.frames[id] && !landed.contains(id) {
                    landed.append(id)
                }
            }
            return landed
        }
        #expect(try order() == order())
    }

    // `animation.cover`

    @Test func exactPausesBeforeAnythingMovesAndImmediateDoesNot() throws {
        #expect(Catalog.take(for: "animation.cover", config: Config()) != nil)
        let exact = try #require(Catalog.take(for: "animation.cover", config: Self.config(cover: .exact)))
        let immediate = try #require(Catalog.take(for: "animation.cover",
                                                  config: Self.config(cover: .immediate)))

        let paused = PreviewModel.state(of: exact, at: 1.4, config: Self.config(cover: .exact),
                                        workingArea: Self.area)
        let prompt = PreviewModel.state(of: immediate, at: 1.4,
                                        config: Self.config(cover: .immediate),
                                        workingArea: Self.area)
        #expect(paused.head == PreviewModel.coverHead)
        #expect(prompt.head == 0)
    }

    /// Under springs the cover holds the old picture for the capture, then the whole motion plays.
    @Test func theHeadIsAWaitAndThenTheWholeMotion() throws {
        var (motion, state) = try Self.played("animation.cover", Self.config(cover: .exact),
                                              from: 0.5, to: 1.2)
        let before = motion.frames(of: state)
        motion.advance(by: PreviewModel.coverHead * 0.9)
        #expect(motion.frames(of: state) == before, "nothing moves until the capture is paid")
        #expect(!motion.isSettled())
        motion.advance(by: PreviewModel.coverHead * 0.2)
        motion.advance(by: 0.05)
        #expect(motion.frames(of: state) != before)
        for _ in 0..<240 { motion.advance(by: 1.0 / 120) }
        #expect(motion.isSettled())
    }

    @Test func immediateMovesAtOnce() throws {
        var (motion, state) = try Self.played("animation.cover", Self.config(cover: .immediate),
                                              from: 0.5, to: 1.2)
        let before = motion.frames(of: state)
        motion.advance(by: 0.05)
        #expect(motion.frames(of: state) != before)
    }

    /// Under a snap the capture is still paid, then everything lands together.
    @Test func aSnapUnderExactWaitsAndThenCuts() throws {
        var (motion, state) = try Self.played("animation.cover", Self.config(.snaps, cover: .exact),
                                              from: 0.5, to: 1.2)
        let before = motion.frames(of: state)
        motion.advance(by: PreviewModel.coverHead * 0.9)
        #expect(motion.frames(of: state) == before)
        motion.advance(by: PreviewModel.coverHead * 0.2)
        #expect(motion.frames(of: state) == state.frames)
    }

    /// No cover, no capture: each window waits only on its app.
    @Test func withNoCoverThereIsNoHead() throws {
        let take = try #require(Catalog.take(for: "animation.cover", config: Self.config(.uncovered)))
        let state = PreviewModel.state(of: take, at: 1.4, config: Self.config(.uncovered),
                                       workingArea: Self.area)
        #expect(state.head == 0)
    }

    // The spring dials

    @Test func aSlackSpringGetsALongerLoopThanAStiffOne() throws {
        func period(_ stiffness: Double) throws -> Double {
            var config = Config()
            config.spring = SpringParams(stiffness: stiffness, dampingRatio: 1)
            return try #require(Catalog.take(for: "animation.spring.stiffness", config: config)).period
        }
        #expect(try period(20) > period(400))
    }

    @Test func everyDialDrivesTheMotionItsOwnSentenceNames() throws {
        // Each dial needs a motion of its own on screen, or the slider drives nothing visible.
        let movement = try #require(Catalog.take(for: "animation.spring.stiffness", config: Config()))
        let glide = try #require(Catalog.take(for: "trackpad.glide.stiffness", config: Config()))

        // A move-window is pure translation, so the spring is the only thing in the shot.
        // Sampled either side of the take's own first beat, whose time is the spring's to decide.
        let config = Config()
        let firstBeat = try #require(movement.beats.first).at
        let before = PreviewModel.state(of: movement, at: firstBeat - 0.1,
                                        config: config, workingArea: Self.area)
        let after = PreviewModel.state(of: movement, at: firstBeat + 0.1,
                                       config: config, workingArea: Self.area)
        for (id, frame) in after.frames {
            #expect(before.frames[id]?.size == frame.size, "a move-window resizes nothing")
        }
        #expect(before.frames != after.frames)

        #expect(movement.scene != glide.scene)
    }
}
