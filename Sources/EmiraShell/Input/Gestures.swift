import Foundation
import EmiraCore

@MainActor
public final class GestureRecognizer {

    /// Low, and safely so: a false positive is a cover over an unmoved desktop, a false negative is dead
    /// strip at the head of every gesture.
    public static let commitThreshold = 0.01

    /// How much longer than the other axis the travel must be, so a diagonal commits to neither.
    public static let dominance = 1.5

    /// Over an order of magnitude past the longest observed gap between samples (about 8 ms).
    public static let watchdogSilence = 0.2

    /// How many trailing samples the lift's velocity is measured over. The final pair alone is noise.
    public static let velocityWindow = 5

    private enum Phase {
        case watching
        case scrolling
        /// Committed vertical, and latched, so a gesture that starts upward can't become a scroll
        /// halfway through.
        case dead
    }

    private struct Episode {
        var phase: Phase = .watching
        let origin: Point
        var latest: Point
        /// Travel the frame has not been handed yet, in normalized units.
        var pending: Double = 0
        var trail: [(x: Double, time: Double)] = []
    }

    private let tapper: any GestureTapper
    private let scheduler: any DelayScheduler
    private let sink: EventSink

    private var episode: Episode?
    /// The watchdog compares two readings of this rather than of a clock, so tests need no time source.
    private var samples: UInt64 = 0
    private var installed = false

    public init(tapper: any GestureTapper, scheduler: any DelayScheduler, sink: EventSink) {
        self.tapper = tapper
        self.scheduler = scheduler
        self.sink = sink
    }

    @discardableResult
    public func observe(_ observed: Bool) -> Bool {
        guard observed != installed else { return installed }
        guard observed else {
            abandon()                       // no more samples ⇒ no lift report is coming
            tapper.remove()
            installed = false
            return false
        }
        installed = tapper.install { [weak self] sample in self?.fold(sample) }
        return installed
    }

    public func stop() {
        observe(false)
    }

    public func fold(_ sample: TouchSample) {
        samples &+= 1
        // Also how every episode ends: the fingers lift one at a time (3 → 2 → 0).
        guard sample.contacts.count == 3, let centre = sample.centre else {
            return end(at: sample.time)
        }
        guard var live = episode else {
            episode = Episode(origin: centre, latest: centre,
                              trail: [(centre.x, sample.time)])
            armWatchdog()
            return
        }
        defer { episode = live }

        let step = centre.x - live.latest.x
        live.latest = centre
        live.trail.append((centre.x, sample.time))
        if live.trail.count > Self.velocityWindow { live.trail.removeFirst() }
        guard live.phase != .dead else { return }
        // From the origin, not the commit, or the strip lags the hand by the threshold for the rest of
        // the gesture.
        live.pending += step
        guard live.phase == .watching else { return }

        let dx = centre.x - live.origin.x
        let dy = centre.y - live.origin.y
        // `dy` is read as a magnitude only, so the pad's bottom-left origin needs no flip.
        if abs(dx) > Self.commitThreshold, abs(dx) > abs(dy) * Self.dominance {
            live.phase = .scrolling
            sink(.trackpadScrollBegan)
        } else if abs(dy) > Self.commitThreshold, abs(dy) > abs(dx) * Self.dominance {
            live.phase = .dead
        }
    }

    public func drain() {
        guard var live = episode, live.phase == .scrolling, live.pending != 0 else { return }
        let travel = live.pending
        live.pending = 0
        episode = live
        sink(.trackpadScrolled(by: travel))
    }

    /// The residue the last frame didn't see goes out off the frame boundary: it's one event at an edge,
    /// and without it the throw would start from where the strip was a frame ago.
    private func end(at time: Double) {
        guard let live = episode else { return }
        episode = nil
        guard live.phase == .scrolling else { return }
        if live.pending != 0 { sink(.trackpadScrolled(by: live.pending)) }
        sink(.trackpadScrollEnded(velocity: velocity(of: live, at: time)))
    }

    /// Decayed by how stale the last sample is, to nothing at `watchdogSilence`, so a hand that stopped
    /// before lifting reads as a stop rather than a flick.
    private func velocity(of live: Episode, at time: Double) -> Double {
        guard let first = live.trail.first, let last = live.trail.last,
              last.time > first.time else { return 0 }
        let rate = (last.x - first.x) / (last.time - first.time)
        let staleness = min(max((time - last.time) / Self.watchdogSilence, 0), 1)
        return rate * (1 - staleness)
    }

    /// Re-armed once per silence window: `DelayScheduler` can't cancel, and a timer per sample would be
    /// 120 a second.
    private func armWatchdog() {
        let seen = samples
        scheduler.schedule(after: Self.watchdogSilence) { [weak self] in
            self?.checkSilence(since: seen)
        }
    }

    private func checkSilence(since seen: UInt64) {
        guard episode != nil else { return }
        guard samples == seen else { return armWatchdog() }   // the pad is alive; look again
        abandon()
    }

    /// The window server disables a tap whose callback overruns, dropping the samples that would have
    /// reported the lift, which would leave a cover up for good. Velocity zero: nothing saw a lift.
    private func abandon() {
        guard let live = episode else { return }
        episode = nil
        guard live.phase == .scrolling else { return }
        sink(.trackpadScrollEnded(velocity: 0))
    }
}
