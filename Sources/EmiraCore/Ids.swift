import Foundation

public struct Id<Tag>: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let raw: UInt64

    public init(_ raw: UInt64) { self.raw = raw }

    public static func < (lhs: Id<Tag>, rhs: Id<Tag>) -> Bool { lhs.raw < rhs.raw }

    public var description: String { "\(Tag.self)#\(raw)" }

    public init(from decoder: any Decoder) throws {
        raw = try decoder.singleValueContainer().decode(UInt64.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

// No workspace tag: workspaces are the fixed `WorkspaceName`s.
public enum WindowTag {}
public enum ColumnTag {}
public enum MonitorTag {}
public enum LayerTag {}

public typealias WindowId = Id<WindowTag>
public typealias ColumnId = Id<ColumnTag>
public typealias MonitorId = Id<MonitorTag>
public typealias LayerId = Id<LayerTag>
