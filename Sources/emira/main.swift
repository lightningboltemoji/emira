import Foundation
import EmiraConfig
import EmiraCore
import EmiraProtocol

enum ExitCode {
    static let success: Int32 = 0
    static let failure: Int32 = 1
    static let usage: Int32 = 2
    static let unavailable: Int32 = 69      // EX_UNAVAILABLE — the daemon isn't there
}

func complain(_ message: String) {
    FileHandle.standardError.write(Data("emira: \(message)\n".utf8))
}

/// `Bundle.main` of an executable in `Contents/MacOS` is the app around it, so this is the daemon's
/// version. Run out of `.build` there's no bundle, and no release.
func bundledVersion() -> String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
}

func help() -> String {
    """
    emira — scrollable tiling for macOS. Sends one command to the running daemon.

    Usage: emira [--dry-run] <command> [arguments]

    Commands:
    \(Vocabulary.usage(of: Vocabulary.verbs.filter { $0.name != ConfigCommand.name }))

    The config — the file is read and written here, and an override is sent to the running daemon:
    \(ConfigCommand.usage)

    Debugging — for tests and troubleshooting. These cannot be bound to a key, and may change:
    \(DebugCommand.usage)

    Options:
      --dry-run     Print the request that would be sent, and exit.
      -h, --help    Show this help.
      --version     Show the build and wire protocol versions.
    """
}

var isDryRun = false
var words: [String] = []

for argument in CommandLine.arguments.dropFirst() {
    switch argument {
    case "-h", "--help":
        print(help())
        exit(ExitCode.success)
    case "--version":
        print("emira \(bundledVersion()) — wire protocol v\(Wire.version)")
        exit(ExitCode.success)
    case "--dry-run":
        isDryRun = true
    default:
        words.append(argument)
    }
}

guard !words.isEmpty else {
    print(help())
    exit(ExitCode.usage)
}

if words.first == ConfigCommand.name, words.dropFirst().first != OverrideIntent.word {
    guard !isDryRun else {
        let named = ([ConfigCommand.name] + words.dropFirst().prefix(1)).joined(separator: " ")
        complain("--dry-run prints the request that would be sent, and '\(named)' sends none")
        exit(ExitCode.usage)
    }
    exit(ConfigCommand.run(Array(words.dropFirst())))
}

do {
    let command = DebugCommand.opens(words[0])
        ? Command.debug(try DebugCommand.parse(Array(words.dropFirst())))
        : try Command.parse(words)
    // Checked here, so a typo is refused where it was typed rather than logged by a daemon nobody reads.
    if case .override(let intent) = command { try ConfigOverrides.check(intent) }
    let request = Request(command)
    let line = try Wire.encode(request)

    if isDryRun {
        FileHandle.standardOutput.write(line)
        exit(ExitCode.success)
    }

    if case .watch = request.command {
        try SocketClient.watch(request) { json in
            print(json)
            fflush(stdout)
        }
    }

    switch try SocketClient.send(request).outcome {
    case .ok:
        // Accepted, not completed: the work happens after we exit.
        exit(ExitCode.success)
    case .state(let json):
        print(json)                                 // `emira debug`
        exit(ExitCode.success)
    case .desktop(let json), .presentation(let json):
        print(json)
        exit(ExitCode.success)
    case .failed(let error):
        complain("\(error)")
        exit(ExitCode.failure)
    }
} catch let error as CommandSyntaxError {
    complain("\(error)")
    complain("run 'emira --help' for the command list")
    exit(ExitCode.usage)
} catch let error as ConfigSyntaxError {
    complain("'config override': \(error.message)")
    complain("run 'emira config explain' for every setting emira has")
    exit(ExitCode.usage)
} catch SocketClientError.daemonUnreachable(let path) {
    complain("\(SocketClientError.daemonUnreachable(path: path))")
    exit(ExitCode.unavailable)
} catch {
    complain("\(error)")
    exit(ExitCode.failure)
}
