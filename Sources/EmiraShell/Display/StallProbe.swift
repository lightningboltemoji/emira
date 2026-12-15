import Darwin
import Foundation
import QuartzCore
import Synchronization

// Names the code holding a main-thread stall, which a frame count can't. A watchdog thread reads a
// heartbeat the main run loop writes; stale while the loop isn't parked in `beforeWaiting`, the main
// thread is inside something synchronous, and is signalled to photograph its own stack.
//
// It costs nothing until a stall, because `/usr/bin/sample` at 1 ms keeps the process warm enough that
// the stalls stop happening. Installed only by `EMIRA_STALL_PROBE=<ms>`.

private let maxFrames = 128
private let maxShots = 12

private nonisolated(unsafe) let shotBuffer =
    UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: maxFrames)
private let shotDepth = Atomic<Int>(0)
private let shotReady = Atomic<Bool>(false)
private nonisolated(unsafe) var mainThread: pthread_t?

/// A signal handler on the main thread, so async-signal-safe: `backtrace` walks frame pointers and
/// allocates nothing. Symbolication waits for the watchdog thread.
private func photograph(_ signal: Int32) {
    let depth = backtrace(shotBuffer, Int32(maxFrames))
    shotDepth.store(Int(depth), ordering: .relaxed)
    shotReady.store(true, ordering: .releasing)
}

public enum StallProbe {

    private static let lastActivity = Atomic<UInt>(0)
    private static let lastStamp = Atomic<UInt64>(0)

    public static func install(threshold: Double) {
        mainThread = pthread_self()
        lastStamp.store(now(), ordering: .relaxed)
        lastActivity.store(CFRunLoopActivity.afterWaiting.rawValue, ordering: .relaxed)

        // `SA_RESTART`, or the signal turns a blocked `read` on the IPC socket into an `EINTR` nothing
        // in the daemon expects.
        var action = sigaction()
        action.__sigaction_u.__sa_handler = photograph
        action.sa_flags = SA_RESTART
        sigemptyset(&action.sa_mask)
        sigaction(SIGPROF, &action, nil)

        // `.commonModes`, so a menu or a resize loop does not take the heartbeat with it.
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.allActivities.rawValue, true, 0
        ) { _, activity in
            lastActivity.store(activity.rawValue, ordering: .relaxed)
            lastStamp.store(now(), ordering: .relaxed)
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)

        let watchdog = Thread { watch(threshold: threshold) }
        watchdog.qualityOfService = .userInteractive
        watchdog.stackSize = 512 << 10
        watchdog.start()
        write("stall probe armed at \(Int(threshold * 1000)) ms\n")
    }

    private static func watch(threshold: Double) {
        let thresholdNanos = UInt64(threshold * 1e9)
        var shots: [[UnsafeMutableRawPointer?]] = []
        var stallStart: UInt64 = 0

        while true {
            usleep(2000)
            let parked = lastActivity.load(ordering: .relaxed) == CFRunLoopActivity.beforeWaiting.rawValue
            let stamp = lastStamp.load(ordering: .relaxed)

            guard !parked, now() &- stamp > thresholdNanos else {
                if !shots.isEmpty {
                    report(shots, nanos: stamp &- stallStart)
                    shots.removeAll()
                }
                continue
            }
            if shots.isEmpty { stallStart = stamp }
            guard shots.count < maxShots else { continue }
            if let shot = photographMain() { shots.append(shot) }
            usleep(15000)
        }
    }

    /// `nil` if the main thread never answered: wedged somewhere a signal can't reach.
    private static func photographMain() -> [UnsafeMutableRawPointer?]? {
        guard let mainThread else { return nil }
        shotReady.store(false, ordering: .relaxed)
        guard pthread_kill(mainThread, SIGPROF) == 0 else { return nil }
        for _ in 0..<200 {
            if shotReady.load(ordering: .acquiring) {
                let depth = shotDepth.load(ordering: .relaxed)
                return (0..<depth).map { shotBuffer[$0] }
            }
            usleep(250)
        }
        return nil
    }

    /// Consecutive identical stacks fold together: where they diverge is the interesting part.
    private static func report(_ shots: [[UnsafeMutableRawPointer?]], nanos: UInt64) {
        var text = String(format: "\n=== main-thread stall: %.1f ms, %d shot(s) ===\n",
                          Double(nanos) / 1e6, shots.count)
        var previous: [String] = []
        for (index, shot) in shots.enumerated() {
            let frames = shot.map(describe)
            guard frames != previous else {
                text += "  [shot \(index + 1)] — identical\n"
                continue
            }
            text += "  [shot \(index + 1)]\n"
            for (depth, frame) in frames.enumerated() {
                text += String(format: "    %2d  %@\n", depth, frame)
            }
            previous = frames
        }
        write(text)
    }

    /// One frame as `image  symbol + offset`. Swift names come out mangled; `swift demangle` reads them.
    private static func describe(_ address: UnsafeMutableRawPointer?) -> String {
        guard let address else { return "?" }
        var info = Dl_info()
        guard dladdr(address, &info) != 0 else {
            return String(format: "0x%llx", UInt(bitPattern: address))
        }
        let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent }
            ?? "?"
        guard let name = info.dli_sname else {
            return String(format: "%@ 0x%llx", image, UInt(bitPattern: address))
        }
        return "\(image)  \(String(cString: name)) + "
            + "\(UInt(bitPattern: address) - UInt(bitPattern: info.dli_saddr))"
    }

    private static func write(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    private static func now() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }
}
