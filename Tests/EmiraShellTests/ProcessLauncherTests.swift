import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

// Spawns real processes: what's worth proving is what a double can't say, that the line reaches a
// shell with its quoting intact and that a failure is reported rather than swallowed.
@Suite @MainActor struct ShellLauncherTests {

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aSuccessfulRunIsSilentAndReachesTheShellIntact() async throws {
        // A path with a space in it, so a naive argv split would fail this.
        let path = NSTemporaryDirectory() + "emira exec \(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: path) }

        let launcher = ShellLauncher()
        var reported: [ShellLauncher.Outcome] = []
        launcher.onOutcome = { reported.append($0) }

        launcher.launch("touch '\(path)'")
        await eventually { FileManager.default.fileExists(atPath: path) }

        #expect(FileManager.default.fileExists(atPath: path))
        #expect(reported.isEmpty)
    }

    @Test func aNonzeroExitIsReported() async {
        let launcher = ShellLauncher()
        var reported: [ShellLauncher.Outcome] = []
        launcher.onOutcome = { reported.append($0) }

        launcher.launch("exit 3")
        await eventually { !reported.isEmpty }

        #expect(reported == [.exited(line: "exit 3", status: 3)])
    }

    /// 127 is what a Homebrew binary gets under launchd's bare PATH, so its diagnostic carries the fix.
    @Test func commandNotFoundExplainsItself() async {
        let launcher = ShellLauncher()
        var reported: [ShellLauncher.Outcome] = []
        launcher.onOutcome = { reported.append($0) }

        launcher.launch("emira-no-such-command-\(UUID().uuidString)")
        await eventually { !reported.isEmpty }

        let outcome = reported.first
        guard case .exited(_, let status) = outcome else {
            Issue.record("expected an exit, got \(String(describing: outcome))")
            return
        }
        #expect(status == 127)
        #expect("\(outcome!)".contains("absolute path"))
    }

    @Test func aSignalledChildIsReportedAsSuch() async {
        let launcher = ShellLauncher()
        var reported: [ShellLauncher.Outcome] = []
        launcher.onOutcome = { reported.append($0) }

        launcher.launch("kill -TERM $$")
        await eventually { !reported.isEmpty }

        guard case .signalled(_, let signal) = reported.first else {
            Issue.record("expected a signal, got \(String(describing: reported.first))")
            return
        }
        #expect(signal == SIGTERM)
    }

    @Test func concurrentLaunchesAreReportedAgainstTheirOwnLines() async {
        let launcher = ShellLauncher()
        var reported: [ShellLauncher.Outcome] = []
        launcher.onOutcome = { reported.append($0) }

        for status in 1...5 { launcher.launch("exit \(status)") }
        await eventually { reported.count == 5 }

        let byLine: [String: Int32] = reported.reduce(into: [:]) { into, outcome in
            if case .exited(let line, let status) = outcome { into[line] = status }
        }
        #expect(byLine == ["exit 1": 1, "exit 2": 2, "exit 3": 3, "exit 4": 4, "exit 5": 5])
    }
}
