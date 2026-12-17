import Foundation

public struct ReplyError: Sendable, Equatable, Codable, Error, CustomStringConvertible {

    public enum Code: String, Sendable, Codable, CaseIterable, Equatable {
        case versionMismatch
        case malformedRequest
        case internalError
        /// Understood and declined, with nothing changed, so a script can fall back.
        case refused
    }

    public let code: Code
    /// A complete sentence — the CLI prints it verbatim after `emira: `.
    public let message: String

    public init(code: Code, message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { message }

    /// The one part of this protocol whose shape must never change — a peer of *any* version has to
    /// be able to read it.
    public static func versionMismatch(daemon: Int, client: Int) -> ReplyError {
        ReplyError(code: .versionMismatch,
                   message: "protocol version mismatch: the daemon speaks v\(daemon), this client "
                          + "speaks v\(client) — install the CLI and the daemon from the same build")
    }

    public static func malformedRequest(_ detail: String) -> ReplyError {
        ReplyError(code: .malformedRequest, message: "malformed request: \(detail)")
    }

    public static func refused(_ reason: String) -> ReplyError {
        ReplyError(code: .refused, message: reason)
    }

    public static func internalError(_ detail: String) -> ReplyError {
        ReplyError(code: .internalError, message: "internal error: \(detail)")
    }
}

/// A struct, so a reply carries the same flat top-level `version` a request does for `Wire.probeVersion`.
public struct Reply: Sendable, Equatable, Codable {

    public enum Outcome: Sendable, Equatable, Codable {
        case ok
        case failed(ReplyError)
        case state(json: String)
        /// A `DesktopStatus`, already encoded.
        case desktop(json: String)
        /// A `PresentationStatus`, already encoded.
        case presentation(json: String)
    }

    public let version: Int
    public let outcome: Outcome

    public init(_ outcome: Outcome, version: Int = Wire.version) {
        self.version = version
        self.outcome = outcome
    }

    public static var ok: Reply { Reply(.ok) }

    public static func failed(_ error: ReplyError) -> Reply { Reply(.failed(error)) }

    public static func state(json: String) -> Reply { Reply(.state(json: json)) }

    public static func desktop(json: String) -> Reply { Reply(.desktop(json: json)) }

    public static func presentation(json: String) -> Reply { Reply(.presentation(json: json)) }

    public var error: ReplyError? {
        if case .failed(let error) = outcome { return error }
        return nil
    }
}
