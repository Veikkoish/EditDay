import Foundation

/// A timeline position: a word index (preferred, survives recuts) or raw seconds.
/// JSON: `{ "word": Int }` | `{ "t": Double }`.
public enum Anchor: Codable, Sendable, Equatable, Hashable {
    case word(Int)
    case t(Double)

    private enum CodingKeys: String, CodingKey {
        case word
        case t
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.word) {
            self = .word(try container.decode(Int.self, forKey: .word))
        } else if container.contains(.t) {
            self = .t(try container.decode(Double.self, forKey: .t))
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Anchor needs \"word\" or \"t\""))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .word(let index): try container.encode(index, forKey: .word)
        case .t(let seconds): try container.encode(seconds, forKey: .t)
        }
    }
}
