import EditDayCore
import EditDayGraphics
import Foundation

/// The values of a motion graphic that can be changed without touching its page. A template describes them in
/// `<name>.params.schema.json`; a bespoke page in its own `<script type="application/json" id="ed-settings">` block:
/// `{ "lineWidth": { "type": "number", "title": "Line width", "default": 8, "minimum": 1, "maximum": 40 } }`.
public enum MotionSettings {
    /// JSON schema of `params.values`, nil when the graphic declares none.
    public static func schema(params: JSONValue?, projectDir: URL) throws(PipelineError) -> JSONValue? {
        if let name = params?["template"]?.stringValue {
            guard let templates = MotionRenderers.templatesDirectory else { return nil }
            return try MotionTemplates.schema(for: name, in: templates)
        }
        guard let path = params?["html"]?.stringValue else { return nil }
        return try pageSchema(MotionPieces.bespokePage(path, projectDir: projectDir))
    }

    static func pageSchema(_ page: URL) throws(PipelineError) -> JSONValue? {
        guard let html = try? String(contentsOf: page, encoding: .utf8) else { return nil }
        let block = /<script\b[^>]*\bid\s*=\s*["']ed-settings["'][^>]*>(?<json>[\s\S]*?)<\/script>/.ignoresCase()
        guard let json = html.firstMatch(of: block)?.output.json else { return nil }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), let properties = value.objectValue,
              properties.values.allSatisfy({ $0["type"]?.stringValue != nil }) else {
            throw .user("\(page.lastPathComponent): ed-settings must be a JSON object of settings, each with a type")
        }
        let schema: JSONValue = ["type": "object", "additionalProperties": false, "properties": value]
        let problems = problems(defaults(schema), schema: schema)
        guard problems.isEmpty else {
            throw .user("\(page.lastPathComponent): ed-settings default: " + problems.prefix(3).joined(separator: "; "))
        }
        return schema
    }

    static func defaults(_ schema: JSONValue) -> JSONValue {
        .object((schema["properties"]?.objectValue ?? [:]).compactMapValues { $0["default"] })
    }

    /// The page's defaults with `values` on top, so the page reads every setting from `edHost.values`.
    static func filled(_ values: JSONValue, schema: JSONValue) -> JSONValue {
        .object((defaults(schema).objectValue ?? [:]).merging(values.objectValue ?? [:]) { _, own in own })
    }

    /// Type problems, plus numbers outside their `minimum`…`maximum`.
    static func problems(_ values: JSONValue, schema: JSONValue) -> [String] {
        var out = MotionTemplates.problems(values, schema: schema)
        for (name, value) in (values.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let number = value.doubleValue, let property = schema["properties"]?[name] else { continue }
            if let low = property["minimum"]?.doubleValue, number < low { out.append("values.\(name): at least \(TimelineItem.number(low))") }
            if let high = property["maximum"]?.doubleValue, number > high { out.append("values.\(name): at most \(TimelineItem.number(high))") }
        }
        return out
    }

    /// Values a graphic would quietly leave out or draw wrong: too many or no list items, a color that is none. Checked
    /// when something is added or changed, never on render: a project that already has them keeps working.
    static func unusable(_ values: JSONValue, schema: JSONValue) -> [String] {
        var out: [String] = []
        for (name, value) in (values.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let property = schema["properties"]?[name] else { continue }
            if let items = value.arrayValue {
                if let low = property["minItems"]?.intValue, items.count < low { out.append("values.\(name): give at least \(low)") }
                if let high = property["maxItems"]?.intValue, items.count > high {
                    out.append("values.\(name): room for \(high), not \(items.count)")
                }
            }
            if property["format"]?.stringValue == "color", let text = value.stringValue, !text.isEmpty, !isColor(text) {
                out.append("values.\(name): use a color such as #FFD60A")
            }
        }
        return out
    }

    /// Hex, a CSS function, or a CSS name.
    static func isColor(_ text: String) -> Bool {
        let hex = /#([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})/, function = /(rgb|hsl|hwb|lab|lch|oklab|oklch|color)a?\(.+\)/
        return text.wholeMatch(of: hex) != nil || text.wholeMatch(of: function) != nil || colorNames.contains(Substring(text.lowercased()))
    }

    private static let colorNames = Set("""
        aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown burlywood cadetblue \
        chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray darkgreen darkgrey \
        darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen darkslateblue darkslategray \
        darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue firebrick floralwhite forestgreen \
        fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory khaki \
        lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen \
        lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray lightslategrey lightsteelblue lightyellow lime \
        limegreen linen magenta maroon mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen mediumslateblue \
        mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive \
        olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum \
        powderblue purple rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue \
        slateblue slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke \
        yellow yellowgreen transparent currentcolor
        """.split(separator: " "))

    /// `text` as the type the schema gives the setting; without a schema, as JSON or else plain text.
    static func parse(_ text: String, name: String, schema: JSONValue?) throws(PipelineError) -> JSONValue {
        let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        guard let schema else { return json ?? .string(text) }
        guard let properties = schema["properties"]?.objectValue, let property = properties[name] else {
            let known = schema["properties"]?.objectValue?.keys.sorted().joined(separator: ", ") ?? ""
            throw .user("no setting '\(name)'" + (known.isEmpty ? "" : " (settings: \(known))"))
        }
        switch property["type"]?.stringValue {
        case "string": return .string(text)
        case "boolean":
            guard let flag = AgentField.flag(text) else { throw .user("\(name) must be on or off") }
            return .bool(flag)
        default:
            guard let json else { throw .user("\(name): cannot read '\(text)' as \(property["type"]?.stringValue ?? "a value")") }
            return json
        }
    }
}
