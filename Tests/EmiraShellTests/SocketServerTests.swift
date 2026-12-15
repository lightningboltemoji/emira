import Darwin
import Foundation
import Testing
import EmiraCore
@testable import EmiraProtocol
@testable import EmiraShell

// Every client call goes through the `async` helpers below: the suite is `@MainActor` and the server
// hops to the main actor to reply, so a synchronous dial from a test would deadlock on the thread it
// needs.
@Suite @MainActor struct SocketServerTests {

    /// Short enough to fit `sockaddr_un`.
    static func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("emira-test-\(UUID().uuidString.prefix(8)).sock").path
    }

    static func snapshot(_ raw: UInt64) -> WindowSnapshot {
        WindowSnapshot(id: WindowId(raw), bundleId: "com.test.app", title: "w", role: .standard,
                       frame: Rect(x: 0, y: 0, width: 200, height: 200))
    }

    /// At the default width presets all three windows fit the viewport, so a `focus left` snaps, with no
    /// clock to settle.
    static func bootedRuntime() -> Runtime {
        let runtime = Runtime(executor: MockExecutor(mode: .simulate))
        runtime.dispatch(.screensChanged([MonitorInfo(id: MonitorId(1),
                                                      frame: Rect(x: 0, y: 0, width: 1000, height: 800))]))
        for i in 1...3 { runtime.dispatch(.windowCreated(snapshot(UInt64(i)))) }
        return runtime
    }

    static func publisher(for runtime: Runtime) -> DesktopPublisher {
        let desktop = DesktopPublisher(names: GuideNames())
        runtime.onStateChanged = { desktop.stateChanged($0) }
        return desktop
    }

    /// Callers `defer { server.stop() }`.
    static func started(at path: String, routing runtime: Runtime,
                        idleTimeout: TimeInterval = 5) throws -> SocketServer {
        let desktop = publisher(for: runtime)
        let presentation = PresentationPublisher(drawn: { [] }, number: { _ in nil })
        let server = SocketServer(path: path, idleTimeout: idleTimeout) {
            RequestRouter.reply(to: $0, from: runtime, desktop: desktop, presentation: presentation)
        }
        desktop.watchers = server
        presentation.watchers = server
        try server.start()
        return server
    }

    /// Not the client's 5 s default: the reply hop queues behind every other `@MainActor` suite in the
    /// process, and these tests claim an answer comes back and is right, never that it is prompt.
    nonisolated static let timeout: TimeInterval = 60

    static func send(_ request: Request, to path: String) async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try SocketClient.send(request, to: path, timeout: timeout)
                })
            }
        }
    }

    /// For the requests the typed API can't express.
    static func exchange(_ line: Data, with path: String) async throws -> Reply {
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try SocketClient.exchange(line: line, to: path, timeout: timeout)
                })
            }
        }
        return try Wire.decode(Reply.self, from: reply)
    }

    static func leaveStaleSocket(at path: String) throws {
        let address = try Wire.socketAddress(for: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(Wire.withSocketAddress(address) { bind(fd, $0, $1) } == 0)
    }

    static func mode(of path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode
    }

    @Test func aCommandRoundTripsIntoThePump() async throws {
        let path = Self.temporaryPath()
        let runtime = Self.bootedRuntime()
        let server = try Self.started(at: path, routing: runtime)
        defer { server.stop() }
        #expect(runtime.state.world.focusedWindow == WindowId(3))

        let reply = try await Self.send(Request(.focus(.left)), to: path)

        #expect(reply.outcome == .ok)
        #expect(reply.version == Wire.version)
        // The reply is sent from the same main-actor turn that dispatched, so by the time the client
        // sees `ok` the state has already moved.
        #expect(runtime.state.world.focusedWindow == WindowId(2))
    }

    @Test func debugAnswersWithTheLiveStateAsJSON() async throws {
        let path = Self.temporaryPath()
        let runtime = Self.bootedRuntime()
        let server = try Self.started(at: path, routing: runtime)
        defer { server.stop() }

        let reply = try await Self.send(Request(.debug(.state)), to: path)

        guard case .state(let json) = reply.outcome else {
            Issue.record("expected a state dump, got \(reply.outcome)")
            return
        }
        // A pretty-printed dump is full of newlines, and it still arrived as exactly one framed line.
        #expect(json.contains("\n"))
        let decoded = try JSONDecoder().decode(State.self, from: Data(json.utf8))
        #expect(decoded == runtime.state)
        #expect(decoded.world.windows.count == 3)
    }

    @Test func aDeferredCommandIsStillAccepted() async throws {
        let path = Self.temporaryPath()
        let server = try Self.started(at: path, routing: Self.bootedRuntime())
        defer { server.stop() }

        #expect(try await Self.send(Request(.cycleWidth), to: path).outcome == .ok)
    }

    @Test func aClientFromAnotherBuildIsToldSoNotDecodeFailed() async throws {
        let path = Self.temporaryPath()
        let server = try Self.started(at: path, routing: Self.bootedRuntime())
        defer { server.stop() }

        let reply = try await Self.send(Request(.focus(.left), version: Wire.version + 1), to: path)

        #expect(reply.error?.code == .versionMismatch)
        #expect(reply.error?.message.contains("v\(Wire.version + 1)") == true)
        #expect(reply.version == Wire.version, "the daemon answers at its own version")
    }

    /// Dropped silently, it would leave a client waiting on a reply that never comes.
    @Test func garbageIsAnsweredNotIgnored() async throws {
        let path = Self.temporaryPath()
        let server = try Self.started(at: path, routing: Self.bootedRuntime())
        defer { server.stop() }

        #expect(try await Self.exchange(Data("not json\n".utf8), with: path).error?.code
                == .malformedRequest)
        // Valid JSON with a version, wrong shape: the probe passes, the decode fails.
        #expect(try await Self.exchange(Data(#"{"version":\#(Wire.version),"nonsense":true}"#.utf8 + [0x0A]), with: path)
                .error?.code == .malformedRequest)
    }

    @Test func aSecondRequestOnTheSameConnectionIsNotExecuted() async throws {
        let path = Self.temporaryPath()
        let runtime = Self.bootedRuntime()
        let server = try Self.started(at: path, routing: runtime)
        defer { server.stop() }

        var both = try Wire.encode(Request(.focus(.left)))
        both.append(try Wire.encode(Request(.focus(.left))))
        #expect(try await Self.exchange(both, with: path).outcome == .ok)

        // One `focus left` from window 3, not two: focus is on 2, not 1.
        #expect(runtime.state.world.focusedWindow == WindowId(2))
    }

    /// Reaped instead, the client would see a dead connection for a command that ran anyway.
    @Test func aReplyHeldUpPastTheIdleDeadlineIsStillDelivered() async throws {
        let path = Self.temporaryPath()
        let runtime = Self.bootedRuntime()
        // A handler slower than its own deadline: what a main actor busy elsewhere looks like from here.
        let desktop = Self.publisher(for: runtime)
        let presentation = PresentationPublisher(drawn: { [] }, number: { _ in nil })
        let server = SocketServer(path: path, idleTimeout: 0.5) { request in
            usleep(1_500_000)
            return RequestRouter.reply(to: request, from: runtime, desktop: desktop,
                                       presentation: presentation)
        }
        try server.start()
        defer { server.stop() }

        #expect(try await Self.send(Request(.focus(.left)), to: path).outcome == .ok)
        #expect(runtime.state.world.focusedWindow == WindowId(2))
    }

    // The socket path (each of these is a destructive bug if it's wrong)

    @Test func theSocketIsCreatedPrivateToThisUser() throws {
        let path = Self.temporaryPath()
        let server = try Self.started(at: path, routing: Self.bootedRuntime())
        defer { server.stop() }

        let mode = try #require(Self.mode(of: path))
        #expect(mode & 0o777 == 0o600, "the socket must not be reachable by other users")
        #expect(mode & S_IFMT == S_IFSOCK)
        #expect(server.isListening)
    }

    @Test func stopUnlinksTheSocketAndStopsListening() throws {
        let path = Self.temporaryPath()
        let server = try Self.started(at: path, routing: Self.bootedRuntime())

        server.stop()

        #expect(Self.mode(of: path) == nil, "the socket file outlived the server")
        #expect(!server.isListening)
        #expect(!SocketClient.isListening(at: path))
        server.stop()                                   // idempotent: a signal handler may double-call
    }

    @Test func aStaleSocketIsReplaced() async throws {
        let path = Self.temporaryPath()
        try Self.leaveStaleSocket(at: path)
        #expect(Self.mode(of: path) != nil, "the stale socket should exist before we start")

        let server = try Self.started(at: path, routing: Self.bootedRuntime())
        defer { server.stop() }

        #expect(try await Self.send(Request(.focus(.left)), to: path).outcome == .ok)
    }

    /// Stolen, the path would take `emira` to whichever process won the race.
    @Test func aLiveDaemonsSocketIsNotStolen() async throws {
        let path = Self.temporaryPath()
        let first = try Self.started(at: path, routing: Self.bootedRuntime())
        defer { first.stop() }

        let second = SocketServer(path: path) { _ in .ok }
        #expect(throws: SocketServerError.alreadyRunning(path)) { try second.start() }

        #expect(try await Self.send(Request(.focus(.left)), to: path).outcome == .ok)
        #expect(first.isListening)
    }

    @Test func aRegularFileAtThePathIsRefusedAndSurvives() throws {
        let path = Self.temporaryPath()
        let contents = "someone else's data"
        try contents.write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let server = SocketServer(path: path) { _ in .ok }
        #expect(throws: SocketServerError.pathOccupied(path)) { try server.start() }

        #expect(try String(contentsOfFile: path, encoding: .utf8) == contents)
        #expect(!server.isListening)
    }

    /// Not left to `bind`: `sun_path` truncates silently, and a truncated path names a different socket.
    @Test func anUnbindablyLongPathIsRefusedUpFront() {
        let long = "/tmp/" + String(repeating: "d", count: 200) + ".sock"
        let server = SocketServer(path: long) { _ in .ok }
        #expect(throws: WireError.socketPathTooLong(path: long, limit: Wire.maxSocketPathBytes)) {
            try server.start()
        }
    }
}
