import Foundation
import Testing

// A fence the module graph can't draw: both modules depend on `EmiraCore`, so the reducer is one
// `import` away. `EmiraGuide` is inside it because a renderer that could read a `State` would be one
// only the daemon could use.

@Suite struct ImportFenceTests {

    /// From this file rather than the working directory, since `swift test` is run from more than one
    /// place.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The geometry (`Layout`, `Strip`, `LayoutMetrics`) and the vocabulary (`Vocabulary`, `Verb`) are
    /// absent on purpose: offering a word is not consuming one, but calling `Command.parse` would be.
    static let forbidden = ["Engine", "State", "Event", "Effect", "Command"]

    @Test(arguments: ["EmiraSettings", "EmiraGuide"])
    func neitherModuleNamesTheReducer(_ module: String) throws {
        let sources = Self.root.appending(path: "Sources/\(module)")
        let files = try FileManager.default
            .subpathsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") }
        #expect(!files.isEmpty, "no sources found under \(sources.path) — the fence is checking nothing")

        for file in files {
            let text = try String(contentsOf: sources.appending(path: file), encoding: .utf8)
            let code = Self.stripped(text)
            for name in Self.forbidden {
                #expect(code.range(of: "\\b\(name)\\b", options: .regularExpression) == nil, """
                \(module)/\(file) names `\(name)`. This module sees the config and the geometry and \
                nothing else — see the boundary rule in EmiraSettings.swift.
                """)
            }
        }
    }

    /// Comments and string literals removed, so a sentence naming the five doesn't trip the fence.
    static func stripped(_ text: String) -> String {
        var code = text
        for pattern in [#"/\*[\s\S]*?\*/"#, #"//[^\n]*"#, #""(?:[^"\\\n]|\\.)*""#] {
            code = code.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return code
    }
}
