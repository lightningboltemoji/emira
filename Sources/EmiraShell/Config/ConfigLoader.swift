import Dispatch
import Foundation
import EmiraConfig
import EmiraCore

@MainActor
public protocol FileWatcher: AnyObject {
    /// `onChange` may fire several times for one save; the caller coalesces.
    func start(_ onChange: @escaping @MainActor () -> Void)
    func stop()
}

public enum ConfigLoadError: Error, CustomStringConvertible {
    case unreadable(path: String, reason: String)
    case syntax(path: String, error: ConfigSyntaxError)

    public var description: String {
        switch self {
        case .unreadable(let path, let reason):
            return "\(path): \(reason)"
        case .syntax(let path, let error):
            // The line goes in the path prefix, so the message is asked for without `description`'s
            // `line N: `.
            return "\(path):\(error.line): \(error.message)"
        }
    }
}

@MainActor
public final class ConfigLoader {

    public let path: String

    public var onLoad: (@MainActor (Result<Config, ConfigLoadError>) -> Void)?

    private let watcher: (any FileWatcher)?
    private let scheduler: any DelayScheduler
    private let coalesce: TimeInterval
    /// `DelayScheduler` can't cancel, so this flag is the coalescing: the one scheduled read sees the
    /// file's final state.
    private var reloadPending = false
    private var lastLoaded: Config?

    /// A `nil` `watcher` disables hot reload.
    public init(path: String = Config.defaultPath(),
                watcher: (any FileWatcher)? = nil,
                scheduler: any DelayScheduler,
                coalesce: TimeInterval = 0.08) {
        self.path = path
        self.watcher = watcher
        self.scheduler = scheduler
        self.coalesce = coalesce
    }

    public func load() -> Result<Config, ConfigLoadError> {
        let result = read()
        if case .success(let config) = result { lastLoaded = config }
        return result
    }

    private func read() -> Result<Config, ConfigLoadError> {
        guard FileManager.default.fileExists(atPath: path) else { return .success(Config()) }
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            return .failure(.unreadable(path: path, reason: error.localizedDescription))
        }
        do {
            return .success(try Config.parse(text))
        } catch let error as ConfigSyntaxError {
            return .failure(.syntax(path: path, error: error))
        } catch {
            return .failure(.unreadable(path: path, reason: "\(error)"))
        }
    }

    /// Failures are always reported: suppressing a repeat would make a save that didn't fix the file
    /// look like one that did.
    func reload() {
        let result = read()
        if case .success(let config) = result {
            let unchanged = config == lastLoaded
            lastLoaded = config
            if unchanged { return }
        }
        onLoad?(result)
    }

    public func start() {
        watcher?.start { [weak self] in self?.fileChanged() }
    }

    public func stop() {
        watcher?.stop()
    }

    private func fileChanged() {
        guard !reloadPending else { return }
        reloadPending = true
        scheduler.schedule(after: coalesce) { [weak self] in
            guard let self else { return }
            self.reloadPending = false
            self.reload()
        }
    }
}

/// The file source is re-armed by path whenever its inode is renamed or unlinked. A file that doesn't
/// exist yet is fine.
@MainActor
public final class ConfigWatcher: FileWatcher {

    private let path: String
    private let directory: String
    private var onChange: (@MainActor () -> Void)?
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?

    public init(watching path: String) {
        self.path = path
        self.directory = (path as NSString).deletingLastPathComponent
    }

    /// Whether the containing directory could be opened; `false` means hot reload is off.
    public var isWatching: Bool { directorySource != nil }

    public func start(_ onChange: @escaping @MainActor () -> Void) {
        guard directorySource == nil else { return }
        self.onChange = onChange
        directorySource = source(for: directory, mask: [.write, .rename, .delete]) { [weak self] _ in
            guard let self else { return }
            // The file may have just been created, or replaced by something we aren't holding.
            if self.fileSource == nil { self.armFileSource() }
            self.onChange?()
        }
        armFileSource()
    }

    public func stop() {
        directorySource?.cancel()
        directorySource = nil
        fileSource?.cancel()
        fileSource = nil
        onChange = nil
    }

    private func armFileSource() {
        fileSource?.cancel()
        fileSource = source(for: path, mask: [.write, .extend, .rename, .delete, .attrib]) { [weak self] events in
            guard let self else { return }
            if events.contains(.rename) || events.contains(.delete) { self.armFileSource() }
            self.onChange?()
        }
    }

    private func source(for path: String, mask: DispatchSource.FileSystemEvent,
                        handler: @escaping @MainActor (DispatchSource.FileSystemEvent) -> Void)
    -> DispatchSourceFileSystemObject? {
        // `O_EVTONLY` doesn't count as a reference that would keep an unmounting volume busy.
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: mask, queue: .main)
        source.setEventHandler { [weak source] in
            let events = source?.data ?? []
            // The main queue *is* the main actor's executor.
            MainActor.assumeIsolated { handler(events) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}
