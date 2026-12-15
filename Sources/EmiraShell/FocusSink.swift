import AppKit
import EmiraCore
import Foundation

// The daemon stands the sink on a display with an `x y` line on its stdin, and stdin closing is the
// daemon going away.

@MainActor
public final class FocusSink {

    public static let flag = "--focus-sink"

    public var onExit: (@MainActor (Int32) -> Void)?

    private let executable: URL
    private var process: Process?
    private var input: FileHandle?

    public init(executable: URL) {
        self.executable = executable
    }

    /// Ahead of need: a process takes the keyboard only once it has checked in with the window server,
    /// which a sink launched on demand hasn't.
    public func start() {
        guard process?.isRunning != true else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = [Self.flag]
        let pipe = Pipe()
        process.standardInput = pipe
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onExit?(status) } }
        }
        do {
            try process.run()
        } catch {
            onExit?(-1)
            return
        }
        self.process = process
        input = pipe.fileHandleForWriting
    }

    /// The running sink's pid. A sink that has exited is started again and answers `nil` this once, for
    /// `start`'s reason.
    public func readyPid() -> pid_t? {
        if let process, process.isRunning { return process.processIdentifier }
        start()
        return nil
    }

    public func stand(on display: Rect) {
        let frame = ScreenGeometry.current().cocoa(display)
        // A sink that died mid-write is `EPIPE`, which the next `readyPid` answers.
        try? input?.write(contentsOf: Data("\(Double(frame.midX)) \(Double(frame.midY))\n".utf8))
    }
}

extension FocusSink {

    public static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let sink = SinkProcess()
        FileHandle.standardInput.readabilityHandler = { handle in
            let data = handle.availableData
            DispatchQueue.main.async { MainActor.assumeIsolated { sink.receive(data) } }
        }
        app.run()
        exit(0)
    }
}

@MainActor
private final class SinkProcess {

    private let window = SinkWindow()
    private var partial = ""

    init() {
        // Ordered in only once brought forward: a window put up at launch is taken by macOS as the
        // launch asking for the front, which would take the keyboard from whatever the user is in.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeKeyboard() }
        }
    }

    private func takeKeyboard() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
    }

    func receive(_ data: Data) {
        guard !data.isEmpty else { exit(0) }
        partial += String(decoding: data, as: UTF8.self)
        var lines = partial.split(separator: "\n", omittingEmptySubsequences: false)
        partial = String(lines.removeLast())
        // Only the newest place matters.
        guard let line = lines.last else { return }
        let numbers = line.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2 else { return }
        window.setFrameOrigin(NSPoint(x: numbers[0], y: numbers[1]))
    }
}

private final class SinkWindow: NSWindow {

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless,
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 0
        hasShadow = false
        ignoresMouseEvents = true
        // Under the normal level, which also keeps it out of the window list emira manages.
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        // On every Space, so taking the keyboard never switches one.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        animationBehavior = .none
        isReleasedWhenClosed = false
        contentView = SwallowingView()
    }

    override var canBecomeKey: Bool { true }
}

/// Swallows every key, so one pressed while emira focuses nothing doesn't beep.
private final class SwallowingView: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {}
}
