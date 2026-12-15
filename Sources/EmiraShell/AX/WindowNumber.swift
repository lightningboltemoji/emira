import ApplicationServices
import Darwin

// Reached by `dlsym`, neither linked nor `dlopen`ed, so a macOS that stops exporting it costs the identity
// join its number rather than costing emira its launch.

enum WindowNumber {

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let getWindow: GetWindow? = {
        // `RTLD_DEFAULT` is a `#define` for `((void *)-2)`, so it does not import into Swift.
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        else { return nil }
        return unsafeBitCast(address, to: GetWindow.self)
    }()

    /// `nil` where the symbol is gone or the element is no window. A round trip into the app like any
    /// read, so it throws `AXUnanswered` on a timeout.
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
