import EditDayCore
import Foundation

/// One setting of a motion graphic, as an editor shows it.
public struct MotionField: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case string, number, integer, boolean
        /// Rows of text, each with one or more parts (`columns`).
        case array
    }

    public struct Column: Equatable, Sendable {
        /// Key of the part in its row; nil when a row is plain text.
        public var key: String?
        public var title: String
    }

    public var name: String
    /// Label from the schema; nil = the name.
    public var title: String?
    public var kind: Kind
    public var value: JSONValue?
    /// The graphic has its own value instead of the default.
    public var isSet = false
    /// Allowed values of a string property (schema `enum`); empty = free text.
    public var options: [String] = []
    public var minimum: Double?
    public var maximum: Double?
    public var isColor = false
    public var columns: [Column] = []
    public var rowLimits: ClosedRange<Int> = 0...Int.max

    /// The settings that have the same name in every graphic (`Resources/motion/templates/README.md`), in the order shown.
    public static let look = ["color", "accentColor", "lineColor", "lineWidth"]
    public var isLook: Bool { Self.look.contains(name) }
    public var label: String { title ?? name }

    /// Where an editor shows it: first what graphics have in common, then what only this one has.
    public enum Group: Sendable { case colors, linesAndText, behindText, own }
    public var group: Group {
        if TextCard.look.contains(name) { return .behindText }
        if isColor { return .colors }
        return ["lineWidth", "size", "width", "align", "font", "position"].contains(name) ? .linesAndText : .own
    }

    /// The few settings worth having beside the timeline: what it says, its main color, its line or text size and, for text, its alignment.
    public static func quick(_ fields: [MotionField]) -> [MotionField] {
        func first(_ names: [String]) -> MotionField? { names.lazy.compactMap { name in fields.first { $0.name == name } }.first }
        let words = fields.first { $0.group == .own && $0.kind == .string && $0.options.isEmpty }
        return [words, first(["lineColor", "color"]), first(["lineWidth", "size"]), first(["align"])].compactMap(\.self)
    }

    /// The background of a text and the outline of its letters, in that order. What has no effect now is left out: the box's settings
    /// without a box, the color of an outline that is not there.
    public static func behindText(_ fields: [MotionField]) -> [MotionField] {
        func field(_ name: String) -> MotionField? { fields.first { $0.name == name } }
        let boxed = field("box")?.value == .bool(true), outlined = (field("outlineWidth")?.value?.doubleValue ?? 0) > 0
        return TextCard.look.compactMap(field).filter { field in
            field.name == "box" || field.name == "outlineWidth" || (field.name == "outlineColor" ? outlined : boxed)
        }
    }

    public var range: ClosedRange<Double>? {
        guard kind == .number || kind == .integer, let minimum, let maximum, minimum < maximum else { return nil }
        return minimum...maximum
    }

    public var text: String {
        if let s = value?.stringValue { return s }
        guard let n = value?.doubleValue else { return "" }
        return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
    }

    /// The typed value for `input`; nil = remove the key. Throws away nothing silently: an unparsable number stays
    /// a string and is rejected by schema validation.
    public func parse(_ input: String) -> JSONValue? {
        if input.isEmpty { return nil }
        switch kind {
        case .number, .integer: return Double(input).map { .number($0) } ?? .string(input)
        case .string, .boolean, .array: return .string(input)
        }
    }

    /// The value as rows of text, one text per column.
    public var rows: [[String]] {
        (value?.arrayValue ?? []).map { row in columns.map { column in (column.key.map { row[$0] } ?? row)?.stringValue ?? "" } }
    }

    /// `rows` as a value. Rows without any text are left out; nil when none is left.
    public func value(rows: [[String]]) -> JSONValue? {
        let filled = rows.filter { row in row.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard !filled.isEmpty else { return nil }
        return .array(filled.map { row in
            guard columns.contains(where: { $0.key != nil }) else { return .string(row.first ?? "") }
            return .object(Dictionary(zip(columns.compactMap(\.key), row.map { JSONValue.string($0) })) { a, _ in a })
        })
    }

    /// The settings of a graphic that can be edited by hand: what it says first, then its look.
    public static func all(schema: JSONValue?, values: [String: JSONValue]) -> [MotionField] {
        let properties = schema?["properties"]?.objectValue ?? [:]
        let fields = properties.compactMap { name, property in field(name, property, own: values[name]) }
        func rank(_ field: MotionField) -> Int {
            if let place = look.firstIndex(of: field.name) { return 20 + place }
            if field.isColor { return 10 }
            return switch field.name { case "title", "text": 0; case "note": 3; default: field.kind == .string && field.options.isEmpty ? 1 : 2 }
        }
        return fields.sorted { (rank($0), $0.name) < (rank($1), $1.name) }
    }

    private static func field(_ name: String, _ property: JSONValue, own: JSONValue?) -> MotionField? {
        guard let type = property["type"]?.stringValue, let kind = Kind(rawValue: type) else { return nil }
        let options = (property["enum"]?.arrayValue ?? []).compactMap(\.stringValue)
        var field = MotionField(name: name, title: property["title"]?.stringValue, kind: kind, value: own ?? property["default"], isSet: own != nil,
                                options: options, minimum: property["minimum"]?.doubleValue, maximum: property["maximum"]?.doubleValue)
        // Pages made before `format` was asked for name their colors "…Color".
        field.isColor = kind == .string && options.isEmpty
            && (property["format"]?.stringValue == "color" || name == "color" || name.hasSuffix("Color"))
        guard kind == .array else { return field }
        let item = property["items"]
        if item?["type"]?.stringValue == "string" { field.columns = [Column(key: nil, title: field.label)] } else {
            let parts = item?["properties"]?.objectValue ?? [:]
            // In the order the schema requires them; an object has none of its own.
            let order = (item?["required"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard !order.isEmpty, Set(order) == Set(parts.keys), parts.values.allSatisfy({ $0["type"]?.stringValue == "string" }) else { return nil }
            field.columns = order.map { Column(key: $0, title: parts[$0]?["title"]?.stringValue ?? $0) }
        }
        let low = max(0, property["minItems"]?.intValue ?? 0)
        field.rowLimits = low...max(low, property["maxItems"]?.intValue ?? Int.max)
        return field
    }
}
