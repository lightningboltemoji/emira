import Foundation

extension AXApplication {

    func withEnhancedUserInterfaceSuspended<T>(_ body: () -> T) -> T {
        guard isEnhancedUserInterfaceOn else { return body() }
        setEnhancedUserInterface(false)
        defer { setEnhancedUserInterface(true) }
        return body()
    }
}
