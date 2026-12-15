import Foundation

@MainActor
public protocol ProcessLauncher: AnyObject {
    /// Returns at once, never waiting on the child.
    func launch(_ line: String)
}

/// `sh`, not the user's login shell, which would make emira depend on a file it doesn't own and
/// pay a shell startup on every keypress. A user who wants their own `PATH` writes
/// `exec /bin/zsh -lc 'ghostty'`.
@MainActor
public final class ShellLauncher: ProcessLauncher {

    /// Never the happy path: the request is already logged where it came in.
    public enum Outcome: Equatable, CustomStringConvertible {
        /// Never a bad command line: `sh` accepts anything and answers by exiting.
        case failed(line: String, reason: String)
        /// `127` is `sh` not finding the command, which is what a bare `PATH` makes of a Homebrew
        /// binary.
        case exited(line: String, status: Int32)
        case signalled(line: String, signal: Int32)

        public var description: String {
            switch self {
            case .failed(let line, let reason):    return "'\(line)' did not start — \(reason)"
            case .exited(let line, let status):
                let hint = status == 127 ? " (command not found — try an absolute path)" : ""
                return "'\(line)' exited \(status)\(hint)"
            case .signalled(let line, let signal): return "'\(line)' killed by signal \(signal)"
            }
        }
    }

    public var onOutcome: (@MainActor (Outcome) -> Void)?

    /// Held until they exit: a `Process` whose last reference drops takes its termination handler
    /// with it.
    private var running: [ObjectIdentifier: Process] = [:]

    public init() {}

    public func launch(_ line: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", line]
        // stdout and stderr are inherited: a pipe nobody drains blocks a chatty child at 64 KB.

        let token = ObjectIdentifier(process)
        process.terminationHandler = { [weak self] finished in
            // Read before hopping: `Process` isn't `Sendable`.
            let status = finished.terminationStatus
            let signalled = finished.terminationReason == .uncaughtSignal
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.running[token] = nil
                guard status != 0 || signalled else { return }
                self.onOutcome?(signalled ? .signalled(line: line, signal: status)
                                          : .exited(line: line, status: status))
            }
        }

        do {
            running[token] = process
            try process.run()
        } catch {
            running[token] = nil
            onOutcome?(.failed(line: line, reason: "\(error)"))
        }
    }
}
