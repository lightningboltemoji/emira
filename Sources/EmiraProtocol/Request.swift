import Foundation
import EmiraCore

/// Metadata only: the daemon never authorizes on it.
public struct Client: Sendable, Equatable, Codable {
    public let pid: Int32

    public init(pid: Int32) {
        self.pid = pid
    }

    public static var current: Client {
        Client(pid: ProcessInfo.processInfo.processIdentifier)
    }
}

public struct Request: Sendable, Equatable, Codable {
    /// Flat and top-level, so `Wire.probeVersion` can read it from a line it can't otherwise decode.
    public let version: Int
    public let command: Command
    public let client: Client

    public init(_ command: Command, client: Client = .current, version: Int = Wire.version) {
        self.version = version
        self.command = command
        self.client = client
    }
}
