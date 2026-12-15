import Foundation
import Testing
import EmiraCore
@testable import EmiraProtocol

/// The happy path needs a server, so it's in `EmiraShellTests/SocketServerTests`.
@Suite struct SocketClientTests {

    static func nonexistentPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("emira-absent-\(UUID().uuidString.prefix(8)).sock").path
    }

    /// The one error the CLI maps to `EX_UNAVAILABLE` (69), which a script retries on.
    @Test func dialingWhereNoDaemonListensIsUnreachable() {
        let path = Self.nonexistentPath()
        #expect(throws: SocketClientError.daemonUnreachable(path: path)) {
            try SocketClient.send(Request(.focus(.left)), to: path)
        }
        #expect(!SocketClient.isListening(at: path))
    }

    @Test func anUnbindablyLongPathFailsBeforeAnySyscall() {
        let long = "/tmp/" + String(repeating: "d", count: 200) + ".sock"
        #expect(throws: WireError.socketPathTooLong(path: long, limit: Wire.maxSocketPathBytes)) {
            try SocketClient.send(Request(.debug(.state)), to: long)
        }
    }

    @Test func aReplyFromAnotherBuildIsAMismatchNotADecodeError() {
        let future = Data(#"{"version":99,"result":"accepted"}"#.utf8)
        #expect(throws: SocketClientError.versionMismatch(daemon: 99, client: Wire.version)) {
            try SocketClient.decodeReply(future)
        }
    }

    @Test func anUndecodableReplyAtOurVersionStaysMalformed() {
        let broken = Data(#"{"version":\#(Wire.version),"result":"accepted"}"#.utf8)
        #expect(throws: WireError.self) { try SocketClient.decodeReply(broken) }
    }
}
