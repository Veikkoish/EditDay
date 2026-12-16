import Foundation

/// String-backed coding key used for unknown-field preservation.
struct AnyCodingKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { self.stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// Helpers for types that keep unknown JSON fields in `extras`.
protocol ExtrasCodingKeys: CodingKey, CaseIterable, RawRepresentable where RawValue == String {}

extension ExtrasCodingKeys {
    static var knownNames: Set<String> { Set(allCases.map(\.rawValue)) }
}

extension Decoder {
    /// Collects every key not in `known` as a `JSONValue`.
    func decodeExtras(excluding known: Set<String>) throws -> [String: JSONValue] {
        let container = try self.container(keyedBy: AnyCodingKey.self)
        var extras: [String: JSONValue] = [:]
        for key in container.allKeys where !known.contains(key.stringValue) {
            extras[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        return extras
    }
}

extension Encoder {
    /// Writes `extras`, skipping keys that collide with known fields.
    func encodeExtras(_ extras: [String: JSONValue], excluding known: Set<String>) throws {
        var container = self.container(keyedBy: AnyCodingKey.self)
        for (key, value) in extras where !known.contains(key) {
            try container.encode(value, forKey: AnyCodingKey(key))
        }
    }
}

extension KeyedDecodingContainer {
    /// Distinguishes an absent key (nil) from an explicit JSON `null` (`.null`).
    func decodeJSONIfPresent(forKey key: Key) throws -> JSONValue? {
        contains(key) ? try decode(JSONValue.self, forKey: key) : nil
    }
}
