import EditDayCore
import EditDayGraphics
import Foundation

/// One built-in template, as `eday motion templates` shows it.
public struct MotionTemplateInfo: Codable, Sendable, Equatable {
    public var name: String
    /// `<name>.params.schema.json`; nil when the template has none.
    public var schema: JSONValue?

    public var humanLine: String {
        let names = cues ?? [], timing = names.isEmpty ? "" : "  cues: " + names.joined(separator: ", ")
        guard case .object(let props)? = schema?["properties"], !props.isEmpty else { return name + timing }
        let required = Set(MotionTemplates.strings(schema?["required"]))
        let params = props.keys.sorted().map { key in
            "\(key)\(required.contains(key) ? "*" : ""):\(props[key]?["type"].flatMap(MotionTemplates.string) ?? "any")"
        }
        return "\(name)  " + params.joined(separator: "  ") + timing
    }

    /// The beats that can be put on a word (`"cues"` in the schema file); nil when the template does not say.
    var cues: [String]? { schema?["cues"].map { MotionTemplates.strings($0) } }
}

/// Template lookup and params validation. The schema subset understood here: `type`, `required`, `properties`,
/// `additionalProperties: false`, `items` and `enum`; other keywords are ignored (`MotionSettings` knows some more).
enum MotionTemplates {
    /// Pages that draw some cards of another template (`MotionSpec.page`).
    static let innerPages: Set<String> = [TextCard.boxPage]

    static func list(in directory: URL?) -> [MotionTemplateInfo] {
        guard let directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.filter { $0.hasSuffix(".html") && !$0.hasPrefix(".") && !innerPages.contains(String($0.dropLast(5))) }.sorted().map { file in
            let name = String(file.dropLast(5))
            return MotionTemplateInfo(name: name, schema: try? schema(for: name, in: directory))
        }
    }

    static func page(for name: String, in directory: URL?, inner: Bool = false) throws(PipelineError) -> URL {
        guard let directory, !name.isEmpty, inner || !innerPages.contains(name), !name.contains("/"), !name.contains("..") else {
            throw .user("unknown template '\(name)'")
        }
        let url = directory.appendingPathComponent("\(name).html")
        guard FileManager.default.fileExists(atPath: url.path) else {
            let names = list(in: directory).map(\.name)
            throw .user("unknown template '\(name)'" + (names.isEmpty ? " (no templates are installed)" : " (templates: \(names.joined(separator: ", ")))"))
        }
        return url
    }

    static func schema(for name: String, in directory: URL) throws(PipelineError) -> JSONValue? {
        let url = directory.appendingPathComponent("\(name).params.schema.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)) } catch {
            throw .user("cannot read \(url.lastPathComponent): \(error)")
        }
    }

    /// Problems of `value` against `schema`, one line each; empty when valid.
    static func problems(_ value: JSONValue, schema: JSONValue, path: String = "values") -> [String] {
        var out: [String] = []
        if let type = schema["type"].flatMap(string), !matches(value, type: type) {
            return ["\(path): expected \(type)"]
        }
        if case .array(let allowed)? = schema["enum"], !allowed.contains(value) {
            out.append("\(path): not one of the allowed values")
        }
        if case .object(let fields) = value {
            let props: [String: JSONValue] = if case .object(let p)? = schema["properties"] { p } else { [:] }
            for key in strings(schema["required"]) where fields[key] == nil { out.append("\(path).\(key): required") }
            for (key, field) in fields.sorted(by: { $0.key < $1.key }) {
                if let sub = props[key] {
                    out += problems(field, schema: sub, path: "\(path).\(key)")
                } else if case .bool(false)? = schema["additionalProperties"] {
                    out.append("\(path).\(key): unknown parameter")
                }
            }
        }
        if case .array(let items) = value, let sub = schema["items"] {
            for (i, item) in items.enumerated() { out += problems(item, schema: sub, path: "\(path)[\(i)]") }
        }
        return out
    }

    static func matches(_ value: JSONValue, type: String) -> Bool {
        switch type {
        case "object": if case .object = value { return true }
        case "array": if case .array = value { return true }
        case "string": if case .string = value { return true }
        case "boolean": if case .bool = value { return true }
        case "null": if case .null = value { return true }
        case "number": return value.doubleValue != nil
        case "integer": return value.doubleValue.map { $0.rounded() == $0 } ?? false
        default: return true
        }
        return false
    }

    static func string(_ value: JSONValue) -> String? {
        if case .string(let s) = value { s } else { nil }
    }

    static func strings(_ value: JSONValue?) -> [String] {
        if case .array(let a)? = value { a.compactMap(string) } else { [] }
    }
}
