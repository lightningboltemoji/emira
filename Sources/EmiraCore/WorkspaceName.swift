import Foundation

/// Ordered by key position, not alphabetically, so `0` follows `9`. Case-strict: `A` isn't a
/// spelling of `a`, since a name is a dictionary key and two spellings would lose an entry.
public struct WorkspaceName: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public static let count = 36

    public let rank: Int

    private init(unchecked rank: Int) {
        self.rank = rank
    }

    public init?(rank: Int) {
        guard (0..<Self.count).contains(rank) else { return nil }
        self.rank = rank
    }

    public init?(_ character: Character) {
        guard let ascii = character.asciiValue else { return nil }
        switch ascii {
        case UInt8(ascii: "1")...UInt8(ascii: "9"):
            self.rank = Int(ascii - UInt8(ascii: "1"))
        case UInt8(ascii: "0"):
            self.rank = 9
        case UInt8(ascii: "a")...UInt8(ascii: "z"):
            self.rank = 10 + Int(ascii - UInt8(ascii: "a"))
        default:
            return nil
        }
    }

    public init?(_ text: String) {
        guard text.count == 1, let character = text.first else { return nil }
        self.init(character)
    }

    public var character: Character {
        switch rank {
        case ..<9:  return Character(UnicodeScalar(UInt8(ascii: "1") + UInt8(rank)))
        case 9:     return "0"
        default:    return Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(rank - 10)))
        }
    }

    public var description: String { String(character) }

    public static func < (lhs: WorkspaceName, rhs: WorkspaceName) -> Bool { lhs.rank < rhs.rank }

    public static let first = WorkspaceName(unchecked: 0)
    public static let last = WorkspaceName(unchecked: count - 1)
    public static let all: [WorkspaceName] = (0..<count).map(WorkspaceName.init(unchecked:))

    public var next: WorkspaceName? { WorkspaceName(rank: rank + 1) }
    public var previous: WorkspaceName? { WorkspaceName(rank: rank - 1) }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let name = WorkspaceName(text) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "'\(text)' is not a workspace name (1-9, 0, then a-z)"))
        }
        self = name
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// So `[WorkspaceName: T]` encodes as an object, not the flat key-value array Swift falls back to.
extension WorkspaceName: CodingKeyRepresentable {
    private struct NameKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ value: String) { self.stringValue = value }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: any CodingKey { NameKey(description) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(codingKey.stringValue)
    }
}
