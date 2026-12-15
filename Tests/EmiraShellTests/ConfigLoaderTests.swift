import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct ConfigLoaderTests {

    final class ManualWatcher: FileWatcher {
        private var onChange: (@MainActor () -> Void)?
        private(set) var isStopped = false

        func start(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
        func stop() { isStopped = true; onChange = nil }
        func fire() { onChange?() }
    }

    final class ManualScheduler: DelayScheduler {
        private var work: [(TimeInterval, @MainActor () -> Void)] = []
        var scheduledDelays: [TimeInterval] { work.map(\.0) }

        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            self.work.append((seconds, work))
        }

        func fire() {
            let due = work
            work.removeAll()
            for (_, item) in due { item() }
        }
    }

    final class Scratch {
        let directory: URL
        var path: String { directory.appendingPathComponent("config.toml").path }

        init() {
            directory = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("emira-config-tests-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func write(_ text: String) {
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }

        func remove() { try? FileManager.default.removeItem(atPath: path) }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    static func loader(_ scratch: Scratch, watcher: ManualWatcher? = nil,
                       scheduler: ManualScheduler = ManualScheduler()) -> ConfigLoader {
        ConfigLoader(path: scratch.path, watcher: watcher, scheduler: scheduler)
    }

    @MainActor final class Reports {
        private(set) var configs: [Config] = []
        private(set) var errors: [String] = []
        var count: Int { configs.count + errors.count }

        func attach(to loader: ConfigLoader) {
            loader.onLoad = { [self] result in
                switch result {
                case .success(let config): configs.append(config)
                case .failure(let error):  errors.append(error.description)
                }
            }
        }
    }

    @Test func aMissingFileIsTheDefaultConfigAndNotAnError() throws {
        let scratch = Scratch()
        let result = Self.loader(scratch).load()
        #expect(try result.get() == Config())
    }

    @Test func aRealFileIsReadAndParsed() throws {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 14\n")
        #expect(try Self.loader(scratch).load().get().columnGap == 14)
    }

    /// `path:line: message` is the shape an editor's error parser reads.
    @Test func aBrokenFileReportsThePathAndTheLine() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 8\ncolum-gap = 4\n")
        guard case .failure(let error) = Self.loader(scratch).load() else {
            Issue.record("expected a diagnostic")
            return
        }
        #expect(error.description == "\(scratch.path):3: unknown setting 'layout.colum-gap'")
    }

    @Test func aFileThatCannotBeReadIsADiagnosticRatherThanACrash() {
        let scratch = Scratch()
        // A directory where the config should be: exists, so the missing-file path doesn't fire, and
        // unreadable, so the parse never starts.
        try? FileManager.default.createDirectory(atPath: scratch.path, withIntermediateDirectories: true)
        guard case .failure(let error) = Self.loader(scratch).load() else {
            Issue.record("expected a diagnostic")
            return
        }
        #expect(error.description.hasPrefix(scratch.path))
    }

    @Test func reloadReportsThroughOnLoad() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 3\n")
        let loader = Self.loader(scratch)
        let reports = Reports()
        reports.attach(to: loader)

        loader.reload()
        #expect(reports.configs.map(\.columnGap) == [3])

        scratch.write("[layout]\ncolumn-gap = 9\n")
        loader.reload()
        #expect(reports.configs.map(\.columnGap) == [3, 9])
    }

    @Test func aBrokenReloadReportsNoConfigSoTheRunningOneStands() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 3\n")
        let loader = Self.loader(scratch)
        let reports = Reports()
        reports.attach(to: loader)
        loader.reload()

        scratch.write("[layout]\ncolumn-gap = oops\n")
        loader.reload()
        #expect(reports.configs.map(\.columnGap) == [3])
        #expect(reports.errors.count == 1)
    }

    /// One save is several filesystem events: a temp file, then a rename over the target.
    @Test func aBurstOfFilesystemEventsIsOneReload() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 1\n")
        let watcher = ManualWatcher()
        let scheduler = ManualScheduler()
        let loader = Self.loader(scratch, watcher: watcher, scheduler: scheduler)
        let reports = Reports()
        reports.attach(to: loader)
        loader.start()

        watcher.fire()
        watcher.fire()
        watcher.fire()
        #expect(reports.count == 0)
        #expect(scheduler.scheduledDelays.count == 1)

        scratch.write("[layout]\ncolumn-gap = 7\n")
        scheduler.fire()
        #expect(reports.configs.map(\.columnGap) == [7])
    }

    @Test func aLaterSaveReloadsAgain() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 1\n")
        let watcher = ManualWatcher()
        let scheduler = ManualScheduler()
        let loader = Self.loader(scratch, watcher: watcher, scheduler: scheduler)
        let reports = Reports()
        reports.attach(to: loader)
        loader.start()

        watcher.fire()
        scheduler.fire()
        scratch.write("[layout]\ncolumn-gap = 2\n")
        watcher.fire()
        scheduler.fire()
        #expect(reports.configs.map(\.columnGap) == [1, 2])
    }

    @Test func deletingTheFileReloadsTheDefaults() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 5\n")
        let watcher = ManualWatcher()
        let scheduler = ManualScheduler()
        let loader = Self.loader(scratch, watcher: watcher, scheduler: scheduler)
        let reports = Reports()
        reports.attach(to: loader)
        loader.start()

        scratch.remove()
        watcher.fire()
        scheduler.fire()
        #expect(reports.errors.isEmpty)
        #expect(reports.configs == [Config()])
    }

    @Test func aFilesystemEventThatChangedNothingIsNotReported() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 5\n")
        let watcher = ManualWatcher()
        let scheduler = ManualScheduler()
        let loader = Self.loader(scratch, watcher: watcher, scheduler: scheduler)
        let reports = Reports()
        reports.attach(to: loader)
        _ = loader.load()
        loader.start()

        watcher.fire()                                        // some other file in the directory
        scheduler.fire()
        #expect(reports.count == 0)

        scratch.write("[layout]\ncolumn-gap = 5   # only a comment changed\n")
        watcher.fire()
        scheduler.fire()
        #expect(reports.count == 0)

        scratch.write("[layout]\ncolumn-gap = 9\n")
        watcher.fire()
        scheduler.fire()
        #expect(reports.configs.map(\.columnGap) == [9])
    }

    /// The daemon manages nothing until a parse succeeds, so this one has to reach it.
    @Test func theFirstParseAfterAFailedBootIsReportedEvenWhenItIsTheDefault() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolum-gap = 4\n")
        let watcher = ManualWatcher()
        let scheduler = ManualScheduler()
        let loader = Self.loader(scratch, watcher: watcher, scheduler: scheduler)
        let reports = Reports()
        guard case .failure = loader.load() else { return #expect(Bool(false)) }
        reports.attach(to: loader)
        loader.start()

        scratch.write("# fixed, and back to saying nothing at all\n")
        watcher.fire()
        scheduler.fire()
        #expect(reports.configs == [Config()])
    }

    @Test func stoppingTearsTheWatchDown() {
        let scratch = Scratch()
        let watcher = ManualWatcher()
        let loader = Self.loader(scratch, watcher: watcher)
        loader.start()
        loader.stop()
        #expect(watcher.isStopped)
    }

    @Test func aLoaderWithoutAWatcherStillReadsTheFileAtBoot() {
        let scratch = Scratch()
        scratch.write("[layout]\ncolumn-gap = 6\n")
        let loader = Self.loader(scratch)
        loader.start()
        guard case .success(let config) = loader.load() else { return #expect(Bool(false)) }
        #expect(config.columnGap == 6)
    }

    @Test func openingAFileThatIsntThereCreatesIt() throws {
        let scratch = Scratch()
        scratch.remove()
        try ConfigFile.create(at: scratch.path)
        let text = try String(contentsOfFile: scratch.path, encoding: .utf8)
        #expect(text == Config.starter)
        // The file emira creates has to be one emira reads, and it has to mean what no file meant.
        #expect(try Config.parse(text) == Config())
    }

    @Test func aFileThatIsntThereBecauseItsDirectoryIsntEither() throws {
        let scratch = Scratch()
        let nested = scratch.directory.appendingPathComponent("nested/deeper/config.toml").path
        try ConfigFile.create(at: nested)
        #expect(FileManager.default.fileExists(atPath: nested))
    }

    /// Even a broken one, which is the file most worth opening.
    @Test func anExistingFileIsLeftExactlyAsItIs() throws {
        let scratch = Scratch()
        scratch.write("[layout]\ncolum-gap = ")
        try ConfigFile.create(at: scratch.path)
        #expect(try String(contentsOfFile: scratch.path, encoding: .utf8) == "[layout]\ncolum-gap = ")
    }

    @Test func creatingTheFileIsNotAReload() throws {
        let scratch = Scratch()
        scratch.remove()
        let watcher = ManualWatcher()
        let scheduler = ManualScheduler()
        let loader = Self.loader(scratch, watcher: watcher, scheduler: scheduler)
        let reports = Reports()
        _ = loader.load()
        reports.attach(to: loader)
        loader.start()

        try ConfigFile.create(at: scratch.path)
        watcher.fire()
        scheduler.fire()
        #expect(reports.count == 0)
    }
}
