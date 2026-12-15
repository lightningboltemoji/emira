import Foundation

// JSON lines: a non-pretty `JSONEncoder` never emits a raw newline, so `\n` frames unambiguously.

public enum Wire {

    /// Bump whenever `Request`/`Reply` change shape in a way an older peer can't read.
    public static let version = 3

    public static let socketEnvironmentKey = "EMIRA_SOCKET"

    public static let socketName = "emira.sock"

    /// `sockaddr_un.sun_path` is 104 bytes, the NUL included.
    public static let maxSocketPathBytes = 103

    public static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  user: String = NSUserName()) -> String {
        if let override = environment[socketEnvironmentKey], !override.isEmpty { return override }
        if let temporary = environment["TMPDIR"], !temporary.isEmpty {
            let path = URL(fileURLWithPath: temporary, isDirectory: true)
                .appendingPathComponent(socketName).path
            if path.utf8.count <= maxSocketPathBytes { return path }
        }
        return "/tmp/emira-\(user).sock"
    }

    public static let maxLineBytes = 1 << 20

    /// Keys sorted so golden tests see the same bytes; slashes unescaped so dumped paths read.
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data: Data
        do {
            data = try encoder.encode(value)
        } catch {
            throw WireError.encodingFailed("could not encode \(T.self): \(error)")
        }
        data.append(0x0A)
        return data
    }

    /// `line` comes without its `\n`, as `LineBuffer` hands it over.
    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: line)
        } catch {
            throw WireError.malformedMessage("could not decode \(T.self): \(error)")
        }
    }

    public static func probeVersion(_ line: Data) -> Int? {
        (try? JSONDecoder().decode(VersionProbe.self, from: line))?.version
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    /// `sun_path` would silently truncate an over-long path, naming a different socket.
    public static func socketAddress(for path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard bytes.count <= maxSocketPathBytes else {
            throw WireError.socketPathTooLong(path: path, limit: maxSocketPathBytes)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        // `sockaddr_un()` zero-fills, so copying the prefix leaves the remainder NUL-terminated.
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    public static func withSocketAddress<Result>(
        _ address: sockaddr_un,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
    ) -> Result {
        withUnsafePointer(to: address) { raw in
            raw.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                body(pointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

public enum WireError: Error, Equatable, CustomStringConvertible {
    case lineTooLong(limit: Int)
    case malformedMessage(String)
    case encodingFailed(String)
    case socketPathTooLong(path: String, limit: Int)

    public var description: String {
        switch self {
        case .lineTooLong(let limit):  return "message exceeded \(limit) bytes without a newline"
        case .malformedMessage(let detail): return "malformed message: \(detail)"
        case .encodingFailed(let detail):   return "could not encode message: \(detail)"
        case .socketPathTooLong(let path, let limit):
            return "socket path is \(path.utf8.count) bytes, over the \(limit)-byte limit: \(path)"
        }
    }
}

public struct LineBuffer {

    public let maxLineBytes: Int

    private var pending = Data()

    public init(maxLineBytes: Int = Wire.maxLineBytes) {
        self.maxLineBytes = maxLineBytes
    }

    public var pendingByteCount: Int { pending.count }

    /// Clears the buffer before throwing `lineTooLong`, so a connection kept open resynchronizes at the
    /// next newline.
    public mutating func append(_ chunk: Data) throws -> [Data] {
        pending.append(chunk)

        var lines: [Data] = []
        var cursor = pending.startIndex
        while let newline = pending[cursor...].firstIndex(of: 0x0A) {
            var line = pending[cursor..<newline]
            if line.last == 0x0D { line = line.dropLast() }         // tolerate CRLF
            if !line.isEmpty { lines.append(Data(line)) }
            cursor = pending.index(after: newline)
        }
        if cursor != pending.startIndex { pending = Data(pending[cursor...]) }

        if pending.count > maxLineBytes {
            pending.removeAll(keepingCapacity: false)
            throw WireError.lineTooLong(limit: maxLineBytes)
        }
        return lines
    }
}
