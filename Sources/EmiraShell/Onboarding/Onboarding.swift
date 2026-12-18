import CoreGraphics
import Foundation

public struct GrantRow: Equatable, Sendable {

    public enum Service: Hashable, Sendable {
        case accessibility
        case screenRecording
    }

    public let service: Service

    /// As System Settings spells it.
    public let name: String

    public let purpose: String

    public let pane: String

    public let url: String

    public var grant: Permissions.Grant

    /// Two states: the public API can't tell "not yet asked" from "refused".
    public var indicator: String { grant.isGranted ? "✅" : "❌" }

    public static func accessibility(_ grant: Permissions.Grant) -> GrantRow {
        GrantRow(service: .accessibility,
                 name: "Accessibility",
                 purpose: "To move and modify windows",
                 pane: "Privacy & Security › Accessibility",
                 url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                 grant: grant)
    }

    public static func screenRecording(_ grant: Permissions.Grant) -> GrantRow {
        GrantRow(service: .screenRecording,
                 name: "Screen Recording",
                 purpose: "To animate transitions",
                 pane: "Privacy & Security › Screen & System Audio Recording",
                 url: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
                 grant: grant)
    }

    /// Monotonic: `Permissions.screenRecording` answers from a cache this process can't clear, so a row
    /// the subprocess probe found granted would revert on the next tick.
    public func refreshed() -> GrantRow {
        guard !grant.isGranted else { return self }
        var next = self
        switch service {
        case .accessibility:   next.grant = Permissions.accessibility
        case .screenRecording: next.grant = Permissions.screenRecording
        }
        return next
    }

    /// What the prompt buys is emira's row in the pane. Its answer is `.denied` until the user acts, so
    /// nothing reads it.
    public func request() {
        switch service {
        case .accessibility:   Permissions.requestAccessibility()
        case .screenRecording: Permissions.requestScreenRecording()
        }
    }
}

public struct OnboardingModel: Equatable, Sendable {

    public static let pollInterval: TimeInterval = 0.3

    public var rows: [GrantRow]

    public init(rows: [GrantRow]) {
        self.rows = rows
    }

    /// `wantsCover` is the file's own `animation.cover`, before `applyEnvironment` clamps it.
    public static func live(wantsCover: Bool) -> OnboardingModel {
        var rows = [GrantRow.accessibility(Permissions.accessibility)]
        if wantsCover { rows.append(.screenRecording(Permissions.screenRecording)) }
        return OnboardingModel(rows: rows)
    }

    public func refreshed() -> OnboardingModel {
        var next = self
        next.rows = rows.map { $0.refreshed() }
        return next
    }

    public var isSatisfied: Bool { rows.allSatisfy(\.grant.isGranted) }

    public var missing: [String] { rows.filter { !$0.grant.isGranted }.map(\.name) }

    public var isAskingForCover: Bool { rows.contains { $0.service == .screenRecording } }

    /// Inline markdown, one string per paragraph.
    public var paragraphs: [String] {
        var text = ["**Accessibility** permissions are required to move, resize, and focus your"
                    + " windows."]
        if isAskingForCover {
            text.append("**Screen Recording** permissions are required for animations: screenshots"
                        + " stand in for real windows during transitions.")
        }
        return text
    }

    public var status: String {
        isSatisfied
            ? "emira must be restarted. Quit and reopen."
            : "Waiting for \(Self.list(missing))…"
    }

    static func list(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}

public enum OnboardingPlacement {

    public static let cornerMargin: CGFloat = 80

    /// macOS centres its own grant prompt, so a window in the top-right corner stands beside it. Clamped
    /// to the working area, since closing is the only way to decline.
    public static func origin(for size: CGSize, in visible: CGRect) -> CGPoint {
        CGPoint(x: max(visible.maxX - size.width - cornerMargin, visible.minX),
                y: max(visible.maxY - size.height - cornerMargin, visible.minY))
    }
}
