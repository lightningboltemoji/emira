import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct MenuBarTests {

    @Test func titleIsTheFocusedWorkspacesAddress() {
        #expect(StatusModel(workspace: .first).title == "1")
        #expect(StatusModel(workspace: WorkspaceName("3")!).title == "3")
        // Rank order is key order, so the tenth address is `0` and the eleventh `a` — the indicator
        // shows the character, never the rank.
        #expect(StatusModel(workspace: WorkspaceName(rank: 9)!).title == "0")
        #expect(StatusModel(workspace: .last).title == "z")
    }

    @Test func aBrokenConfigTakesTheTitle() {
        var model = StatusModel(workspace: WorkspaceName("4")!)
        #expect(model.title == "4")

        model.configStatus = .broken("/tmp/config.toml:3: unknown setting 'layout.colum-gap'")
        #expect(model.title == "!")
        #expect(model.tooltip.contains("4"))

        model.configStatus = .loaded
        #expect(model.title == "4")
    }

    @Test func theTooltipNamesWhatTheOtherDisplaysAreShowing() {
        let alone = StatusModel(workspace: WorkspaceName("4")!)
        #expect(alone.tooltip == "emira — workspace 4")

        let desktop = StatusModel(workspace: WorkspaceName("4")!,
                                  elsewhere: [WorkspaceName("7")!, .last])
        #expect(desktop.title == "4", "the acting display keeps the one character there is")
        #expect(desktop.tooltip == "emira — workspace 4 (also 7, z)")
    }

    @Test func aBrokenConfigKeepsEveryDisplaysAddressInTheTooltip() {
        let model = StatusModel(workspace: WorkspaceName("4")!, elsewhere: [WorkspaceName("7")!],
                                configStatus: .broken("/tmp/config.toml:3: bad"))
        #expect(model.title == "!")
        #expect(model.tooltip.contains("4"))
        #expect(model.tooltip.contains("7"))
    }

    @Test func aConfigThatNeverLoadedTakesTheTitleAndSaysWhy() {
        let model = StatusModel(workspace: WorkspaceName("4")!,
                                configStatus: .neverLoaded("/tmp/config.toml:3: bad"))
        #expect(model.title == "!")
        #expect(!model.tooltip.contains("4"))
        #expect(model.tooltip.contains("not managing"))
    }

    @Test func theTwoFailuresSayDifferentThingsAboutTheSameDiagnostic() {
        let error = "/tmp/config.toml:3: bad"
        let broken = StatusModel(configStatus: .broken(error)).consequence
        let never = StatusModel(configStatus: .neverLoaded(error)).consequence

        #expect(broken != nil && never != nil)
        #expect(broken != never)
        #expect(StatusModel(configStatus: .loaded).consequence == nil)
        #expect(StatusModel(configStatus: .broken(error)).diagnosticLines()
                == StatusModel(configStatus: .neverLoaded(error)).diagnosticLines())
    }

    @Test func aHealthyConfigContributesNoMenuLines() {
        #expect(StatusModel(workspace: .first).diagnosticLines().isEmpty)
    }

    @Test func theDiagnosticWrapsWithoutBreakingThePath() {
        let path = "/Users/someone/.config/emira/config.toml:3"
        let model = StatusModel(workspace: .first,
                                configStatus: .broken("\(path): unknown setting 'layout.colum-gap'"))
        let lines = model.diagnosticLines(width: 40)

        #expect(lines.count > 1)
        #expect(lines.joined(separator: " ") == model.configStatus.error)
        // A path is left over-long rather than cut: a cut path can't be pasted into a terminal.
        #expect(lines.contains(path + ":"))
    }

    @Test func wrappingIsGreedyAndDropsNothing() {
        let lines = StatusModel.wrap("aaa bbb ccc ddd", at: 7)
        #expect(lines == ["aaa bbb", "ccc ddd"])
    }

    // The seam it hangs off

    @Test func stateChangesAreReportedOncePerDrainNotOncePerEvent() {
        let executor = MockExecutor()
        let runtime = Runtime(state: RuntimeTests.booted(config: RuntimeTests.fullWidth),
                              executor: executor)

        var reports: [WorkspaceName] = []
        runtime.onStateChanged = { reports.append($0.monitors.shown) }

        runtime.dispatch(.windowCreated(RuntimeTests.snapshot(1)))
        #expect(reports.count == 1)

        runtime.dispatch(.command(.focusWorkspace(.name(WorkspaceName("3")!))))
        #expect(reports.count == 2)
        #expect(reports.last == WorkspaceName("3"))
    }

    @Test func theObserverOnlyEverSeesSettledState() {
        let executor = MockExecutor()
        let runtime = Runtime(state: RuntimeTests.booted(config: RuntimeTests.fullWidth, windows: 2),
                              executor: executor)

        var sawUnsettled = false
        runtime.onStateChanged = { _ in
            if runtime.isPumping { sawUnsettled = true }
        }

        runtime.dispatch(.command(.focus(.right)))
        runtime.dispatch(.command(.focus(.left)))

        #expect(!sawUnsettled)
    }
}
