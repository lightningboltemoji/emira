import EmiraCore

// Fixtures build worlds out of `windowCreated`s, which animate, so they close the transition the way
// the daemon does rather than assume instant placement.

@MainActor
func settled(_ start: State, _ effects: [Effect] = []) -> State {
    var s = start
    var queue = effects
    for _ in 0..<4000 {
        var feedback: [Event] = []
        for effect in queue {
            switch effect {
            case .capture(_, let w, _): feedback.append(.captureReady(w))
            case .confirmFocus(let w, _, _): feedback.append(.focusConfirmed(w))
            case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
            case .setFrame(let w, _), .park(let w, _): feedback.append(.axLanded(w))
            default: continue
            }
        }
        queue = []
        if feedback.isEmpty {
            guard s.motion.isTransitioning else { return s }
            feedback = [.tick(dt: 1.0 / 120)]
        }
        for event in feedback {
            let (next, out) = Engine.reduce(s, event)
            s = next
            queue += out
        }
    }
    return s
}

@MainActor
func settledAfter(_ s: State, _ event: Event) -> State {
    let (next, effects) = Engine.reduce(s, event)
    return settled(next, effects)
}
