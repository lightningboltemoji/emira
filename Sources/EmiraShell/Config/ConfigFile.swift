import AppKit
import Foundation
import EmiraConfig
import EmiraCore

// No `$EDITOR`: a daemon launchd started has none. macOS types `.toml` as plain text, so LaunchServices
// always has something to open it with.

public enum ConfigFile {

    @MainActor
    public static func open(at path: String) throws {
        try create(at: path)
        let url = URL(fileURLWithPath: path)
        // Finder can always show it, and Open With is a right-click from there.
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// A missing file has no handler to open it, so it's made first. One that exists, parsed or not, is
    /// left alone.
    static func create(at path: String) throws {
        guard !FileManager.default.fileExists(atPath: path) else { return }
        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
        try Data(Config.starter.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
