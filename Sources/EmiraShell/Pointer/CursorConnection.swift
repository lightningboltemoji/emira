import CoreGraphics
import Darwin
import Foundation

// Looked up with `dlsym`, never linked: arm64 binaries use chained fixups with no lazy binding, so a
// linked symbol a later macOS dropped would fail in dyld before `main`. The property is set on the first
// hide, so with `[pointer] hide` off emira makes no private call at all.

/// Lets this connection hide the cursor while it isn't frontmost. `CGDisplayHideCursor` itself is
/// public, and lives on the other side of the seam.
@MainActor
enum CursorConnection {

    /// `CGSMainConnectionID()` — this process's window-server connection.
    private typealias MainConnectionID = @convention(c) () -> Int32

    /// `CGSSetConnectionProperty(cid, target, key, value)` — a `CGError` in the return.
    private typealias SetConnectionProperty =
        @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    /// The property that makes a background app's `CGDisplayHideCursor` take effect.
    private static let propertyKey = "SetsCursorInBackground"

    private static let mainConnectionID: MainConnectionID? = symbol("CGSMainConnectionID")
    private static let setConnectionProperty: SetConnectionProperty? =
        symbol("CGSSetConnectionProperty")

    static var isAvailable: Bool { mainConnectionID != nil && setConnectionProperty != nil }

    private static var isMarked = false

    /// A property that stops being honoured while the symbol survives is a silent no-op nothing can
    /// detect.
    static func markConnection() -> Bool {
        guard !isMarked else { return true }
        guard let mainConnectionID, let setConnectionProperty else { return false }
        let connection = mainConnectionID()
        isMarked = setConnectionProperty(connection, connection, propertyKey as CFString,
                                         kCFBooleanTrue) == 0
        return isMarked
    }

    /// From what's already loaded rather than a library opened by path: CoreGraphics is linked for its
    /// public half anyway.
    private static func symbol<T>(_ name: String) -> T? {
        // `RTLD_DEFAULT` is a `#define` for `((void *)-2)`, so it does not import into Swift.
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }
}
