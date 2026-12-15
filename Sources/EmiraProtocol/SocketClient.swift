import Darwin
import Foundation
import EmiraCore

// Blocking on purpose: `emira` is a one-shot process with no run loop and nothing else to do while it
// waits. The daemon's side must never block its main thread.

public enum SocketClientError: Error, Equatable, CustomStringConvertible {
    case daemonUnreachable(path: String)
    case timedOut(seconds: TimeInterval)
    case closedWithoutReply
    /// A `watch` that had answered at least once, then closed.
    case streamEnded
    /// The mirror of `ReplyError.versionMismatch`, for when the *reply* is the unreadable message.
    case versionMismatch(daemon: Int, client: Int)
    case systemCall(String, code: Int32)

    public var description: String {
        switch self {
        case .daemonUnreachable(let path):
            return "no daemon is listening at \(path) — is emira-daemon running?"
        case .timedOut(let seconds):
            return "the daemon did not answer within \(Int(seconds))s"
        case .closedWithoutReply:
            return "the daemon closed the connection without answering"
        case .streamEnded:
            return "the daemon stopped streaming — it quit or restarted"
        case .versionMismatch(let daemon, let client):
            return "protocol version mismatch: the daemon speaks v\(daemon), this client speaks "
                 + "v\(client) — install the CLI and the daemon from the same build"
        case .systemCall(let name, let code):
            return "\(name) failed: \(String(cString: strerror(code))) (errno \(code))"
        }
    }
}

public enum SocketClient {

    /// `timeout` bounds the write and the wait for an answer, which means accepted, not completed.
    public static func send(_ request: Request,
                            to path: String = Wire.socketPath(),
                            timeout: TimeInterval = 5) throws -> Reply {
        try decodeReply(exchange(line: try Wire.encode(request), to: path, timeout: timeout))
    }

    /// Split out of `send` so a test can send a malformed line.
    static func exchange(line: Data, to path: String, timeout: TimeInterval = 5) throws -> Data {
        let fd = try connect(to: path, timeout: timeout)
        defer { close(fd) }

        try writeAll(line, to: fd, timeout: timeout)
        // Half-close so a daemon reading to EOF sees a clean end of request instead of waiting on us.
        shutdown(fd, SHUT_WR)

        var buffer = LineBuffer()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let received = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if received > 0 {
                if let line = try buffer.append(Data(chunk[0..<received])).first { return line }
                continue
            }
            if received == 0 { throw SocketClientError.closedWithoutReply }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { throw SocketClientError.timedOut(seconds: timeout) }
            throw SocketClientError.systemCall("read", code: errno)
        }
    }

    /// Never returns normally: the stream ending throws `streamEnded`, and a caller stops early by
    /// throwing from `line`. `timeout` bounds only dialing and asking: a quiet desktop is silent for hours.
    public static func watch(_ request: Request = Request(.watch(.desktop)),
                             to path: String = Wire.socketPath(),
                             timeout: TimeInterval = 5,
                             _ line: (String) throws -> Void) throws -> Never {
        let fd = try connect(to: path, timeout: timeout)
        defer { close(fd) }

        try writeAll(try Wire.encode(request), to: fd, timeout: timeout)
        // No half-close: the daemon hears a watcher leave as its end of the socket closing.
        var forever = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &forever, socklen_t(MemoryLayout<timeval>.size))

        var buffer = LineBuffer()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var answered = false
        while true {
            let received = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if received > 0 {
                for reply in try buffer.append(Data(chunk[0..<received])) {
                    switch try decodeReply(reply).outcome {
                    case .desktop(let json), .presentation(let json):
                        answered = true
                        try line(json)
                    case .failed(let error):
                        throw error
                    case let other:
                        throw WireError.malformedMessage("a watch was answered with \(other)")
                    }
                }
                continue
            }
            if received == 0 { throw answered ? SocketClientError.streamEnded : .closedWithoutReply }
            if errno == EINTR { continue }
            throw SocketClientError.systemCall("read", code: errno)
        }
    }

    public static func isListening(at path: String) -> Bool {
        guard let fd = try? connect(to: path, timeout: 1) else { return false }
        close(fd)
        return true
    }

    private static func connect(to path: String, timeout: TimeInterval) throws -> Int32 {
        let address = try Wire.socketAddress(for: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketClientError.systemCall("socket", code: errno) }

        var succeeded = false
        defer { if !succeeded { close(fd) } }

        var enabled: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var bound = timeval(tv_sec: Int(timeout),
                            tv_usec: __darwin_suseconds_t((timeout - Double(Int(timeout))) * 1e6))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &bound, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &bound, socklen_t(MemoryLayout<timeval>.size))

        let result = Wire.withSocketAddress(address) { pointer, length in
            Darwin.connect(fd, pointer, length)
        }
        guard result == 0 else {
            let code = errno
            // No socket file, or a socket file with nothing behind it: same story for a user.
            if code == ENOENT || code == ECONNREFUSED { throw SocketClientError.daemonUnreachable(path: path) }
            throw SocketClientError.systemCall("connect", code: code)
        }
        succeeded = true
        return fd
    }

    private static func writeAll(_ data: Data, to fd: Int32, timeout: TimeInterval) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 { offset += written; continue }
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw SocketClientError.timedOut(seconds: timeout) }
                throw SocketClientError.systemCall("write", code: errno)
            }
        }
    }

    static func decodeReply(_ line: Data) throws -> Reply {
        do {
            return try Wire.decode(Reply.self, from: line)
        } catch {
            if let peer = Wire.probeVersion(line), peer != Wire.version {
                throw SocketClientError.versionMismatch(daemon: peer, client: Wire.version)
            }
            throw error
        }
    }
}
