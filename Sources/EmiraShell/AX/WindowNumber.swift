import ApplicationServices
import Darwin

// **`PRINCIPLES.md` §2's second exception, and the only private symbol the truth plane touches.**
//
// Reached by `dlsym`, neither linked nor `dlopen`ed, so a macOS that stops exporting it costs the identity
// join its number rather than costing emira its launch (see `CursorConnection` for why linking would).
// The answer only ever narrows the entries `WindowIdentity.bind` already found on the window's own frame:
// without it the join is the public one, and no window is placed anywhere that join would not place it.
// Deletable in one commit if the policy is ever reversed.

/// A window's public number, asked of the Accessibility API — what the frame join infers, answered.
enum WindowNumber {

    /// `_AXUIElementGetWindow(element, &number)` — HIServices; an `AXError` in the return.
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let getWindow: GetWindow? = {
        // `RTLD_DEFAULT` is a `#define` for `((void *)-2)`, so it does not import into Swift.
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        else { return nil }
        return unsafeBitCast(address, to: GetWindow.self)
    }()

    /// The number of the window `element` is, or `nil` where the symbol is gone or the element is no
    /// window (Finder's desktop answers `kAXErrorIllegalArgument`). A round trip into the app like any
    /// read, so it throws `AXUnanswered` on a timeout: a silence is not "no number".
    static func of(_ element: AXUIElement) throws -> CGWindowID? {
        guard let getWindow else { return nil }
        var number: CGWindowID = 0
        switch getWindow(element, &number) {
        case .success: return number == 0 ? nil : number
        case .cannotComplete: throw AXUnanswered()
        default: return nil
        }
    }
}
