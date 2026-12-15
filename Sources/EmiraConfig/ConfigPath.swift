import Foundation
import EmiraCore

extension Config {
    public static func defaultPath() -> String {
        if let override = ProcessInfo.processInfo.environment["EMIRA_CONFIG"], !override.isEmpty {
            return override
        }
        return NSHomeDirectory() + "/.config/emira/config.toml"
    }

    /// Not `ConfigSchema.document`: a file that writes a default down pins it against ever changing.
    public static let starter = """
    # Every setting is at its default until it is written down here — an absent key keeps its default,
    # and a key emira does not know is an error naming its line. `emira config explain` prints the lot:
    # what each setting is, what it may be, and what it is now.

    """
}
