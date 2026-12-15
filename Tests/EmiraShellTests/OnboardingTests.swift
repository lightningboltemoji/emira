import CoreGraphics
import Foundation
import Testing
@testable import EmiraShell

@Suite @MainActor struct OnboardingTests {

    static func model(_ rows: [GrantRow]) -> OnboardingModel {
        OnboardingModel(rows: rows)
    }

    // What is asked for

    @Test func askingForTheCoverIsWhatMakesScreenRecordingARow() {
        #expect(!OnboardingModel.live(wantsCover: false).isAskingForCover)
        #expect(OnboardingModel.live(wantsCover: true).isAskingForCover)

        for wantsCover in [true, false] {
            let model = OnboardingModel.live(wantsCover: wantsCover)
            #expect(model.rows.first?.service == .accessibility)
            #expect(model.rows.count == (wantsCover ? 2 : 1))
        }
    }

    // When boot may proceed

    @Test func everyRowIsRequired() {
        // Satisfaction is just "all of them" — the optional grant is the one that isn't there.
        #expect(Self.model([.accessibility(.denied), .screenRecording(.granted)]).isSatisfied == false)
        #expect(Self.model([.accessibility(.granted), .screenRecording(.denied)]).isSatisfied == false)
        #expect(Self.model([.accessibility(.granted), .screenRecording(.granted)]).isSatisfied)
        #expect(Self.model([.accessibility(.granted)]).isSatisfied)
    }

    @Test func missingNamesTheOutstandingGrantsInOrder() {
        #expect(Self.model([.accessibility(.denied), .screenRecording(.denied)]).missing
                == ["Accessibility", "Screen Recording"])
        #expect(Self.model([.accessibility(.granted), .screenRecording(.denied)]).missing
                == ["Screen Recording"])
        #expect(Self.model([.accessibility(.granted), .screenRecording(.granted)]).missing.isEmpty)
    }

    // What it says

    @Test func theStatusLineReadsAsASentenceAtEveryCount() {
        #expect(Self.model([.accessibility(.denied), .screenRecording(.denied)]).status
                == "Waiting for Accessibility and Screen Recording…")
        #expect(Self.model([.accessibility(.denied)]).status == "Waiting for Accessibility…")
    }

    @Test func aSatisfiedModelAsksForTheRestart() {
        let status = Self.model([.accessibility(.granted), .screenRecording(.granted)]).status
        #expect(status.contains("restarted"))
        #expect(status.contains("Quit"))
        #expect(!status.contains("Waiting"))
    }

    @Test func listGrowsWithoutLosingItsGrammar() {
        #expect(OnboardingModel.list([]) == "")
        #expect(OnboardingModel.list(["A"]) == "A")
        #expect(OnboardingModel.list(["A", "B"]) == "A and B")
        #expect(OnboardingModel.list(["A", "B", "C"]) == "A, B and C")
    }

    @Test func aParagraphPerGrantAsked() {
        let asking = Self.model([.accessibility(.denied), .screenRecording(.denied)]).paragraphs
        #expect(asking.count == 2)
        #expect(asking[0].contains("**Accessibility**"))
        // The config's waiver of Screen Recording is deliberately unadvertised. The paragraph says
        // "during transitions" as prose, so the check is on the setting as a file spells it.
        #expect(asking[1].contains("**Screen Recording**"))
        #expect(!asking.contains { $0.contains("animation.transition") || $0.contains("transition =") })

        #expect(Self.model([.accessibility(.denied)]).paragraphs.count == 1)
    }

    @Test func theBlurbReadsAsProseAcrossItsSeams() {
        let asking = Self.model([.accessibility(.denied), .screenRecording(.denied)]).paragraphs
        #expect(asking[0] == "**Accessibility** permissions are required to move, resize, and focus"
                + " your windows.")
        #expect(asking[1] == "**Screen Recording** permissions are required for animations:"
                + " screenshots stand in for real windows during transitions.")
    }

    // Reading a grant this process can't read

    @Test func aGrantOnceSeenIsNotUnseen() {
        // The probe writes `.granted` into a row whose in-process read still says otherwise.
        var row = GrantRow.screenRecording(.denied)
        row.grant = .granted
        #expect(row.refreshed().grant == .granted)

        // No assertion that a denied row stays denied: that reads the real grant, which this process
        // inherits from whatever launched it.
        var model = Self.model([.accessibility(.granted), .screenRecording(.denied)])
        model.rows[1].grant = .granted
        #expect(model.refreshed().isSatisfied)
    }

    @Test func theIndicatorSaysOnlyWhetherTheGrantIsIn() {
        #expect(GrantRow.accessibility(.granted).indicator == "✅")
        #expect(GrantRow.accessibility(.denied).indicator == "❌")
    }

    @Test func everyRowNamesAPaneAndADeepLinkIntoIt() {
        for row in [GrantRow.accessibility(.denied), .screenRecording(.denied)] {
            #expect(row.url.hasPrefix("x-apple.systempreferences:"))
            #expect(row.pane.hasPrefix("Privacy & Security › "))
            #expect(!row.purpose.isEmpty)
        }
    }

    // Where it opens

    @Test func theWindowOpensInTheTopRightCorner() {
        let visible = CGRect(x: 0, y: 0, width: 1800, height: 1130)
        let size = CGSize(width: 468, height: 390)
        let margin = OnboardingPlacement.cornerMargin
        let origin = OnboardingPlacement.origin(for: size, in: visible)

        #expect(origin.x == visible.maxX - size.width - margin)
        #expect(origin.y == visible.maxY - size.height - margin)
        #expect(origin.x + size.width < visible.maxX)
        #expect(origin.y + size.height < visible.maxY)
    }

    @Test func theCornerCannotCollideWithACentredPrompt() {
        let visible = CGRect(x: 0, y: 0, width: 1800, height: 1130)
        let origin = OnboardingPlacement.origin(for: CGSize(width: 468, height: 390), in: visible)

        let prompt = CGRect(x: visible.midX - 320, y: visible.minY, width: 640, height: visible.height)
        #expect(origin.x > prompt.maxX)
    }

    @Test func placementRespectsWhereTheScreenActuallyIs() {
        // A menu bar, a Dock and a second display to the left all arrive as a non-zero origin.
        let visible = CGRect(x: -2560, y: 300, width: 2560, height: 1600)
        let size = CGSize(width: 468, height: 390)
        let origin = OnboardingPlacement.origin(for: size, in: visible)
        #expect(origin.x == visible.maxX - size.width - OnboardingPlacement.cornerMargin)
        #expect(origin.y == visible.maxY - size.height - OnboardingPlacement.cornerMargin)
    }

    @Test func aWindowTallerThanTheScreenStaysReachable() {
        let visible = CGRect(x: 0, y: 0, width: 400, height: 300)
        let origin = OnboardingPlacement.origin(for: CGSize(width: 600, height: 500), in: visible)
        #expect(origin == CGPoint(x: visible.minX, y: visible.minY))
    }

    @Test func aScreenTooShortForTheMarginKeepsTheWindowOnIt() {
        let visible = CGRect(x: 0, y: 100, width: 1000, height: 460)
        let size = CGSize(width: 468, height: 420)
        let origin = OnboardingPlacement.origin(for: size, in: visible)
        #expect(origin.y == visible.minY)
        #expect(origin.y + size.height <= visible.maxY)
        #expect(origin.x == visible.maxX - size.width - OnboardingPlacement.cornerMargin)
    }
}
