import EditDayCore
import Foundation

/// How good a render is. Everything else about the picture stays the same, so what is approved is what gets rendered.
public struct BlenderQuality: Sendable, Equatable {
    public var name: String
    public var samples: Int
    /// Every n-th frame is rendered and held.
    public var step: Int
    public var halfSize: Bool

    public static let clay = BlenderQuality(name: "clay", samples: 1, step: 1, halfSize: true)
    public static let draft = BlenderQuality(name: "draft", samples: 8, step: 3, halfSize: true)
    public static let medium = BlenderQuality(name: "medium", samples: 8, step: 1, halfSize: true)
    public static let final = BlenderQuality(name: "final", samples: 16, step: 1, halfSize: false)
    public static let all = [clay, draft, medium, final]
    public static let sampleRange = 1...1024

    public static func named(_ name: String) throws(PipelineError) -> BlenderQuality {
        guard let found = all.first(where: { $0.name == name }) else {
            throw .user("unknown quality '\(name)' (use \(all.map(\.name).joined(separator: ", ")))")
        }
        return found
    }

    func size(_ width: Int, _ height: Int) -> PixelSize {
        let even = { (n: Int) in max(2, Int((Double(n) / (halfSize ? 4 : 2)).rounded()) * 2) }
        return PixelSize(width: even(width), height: even(height))
    }
}

/// The `key=value` settings of a shot, checked before Blender starts.
public enum BlenderShotSettings {
    public static let shots = ["orbit", "push", "slide", "explode", "buildup", "file", "custom"]
    static let looks = ["studio", "file"], backgrounds = ["dark", "transparent", "file"]

    enum Kind { case number(ClosedRange<Double>), flag, text([String]?), list, materials }

    static let keys: [String: (kind: Kind, help: String)] = [
        "azimuth": (.number(-360...360), "camera direction in degrees, 0 = front, + = to the right"),
        "height": (.number(-89...89), "camera height in degrees"),
        "zoom": (.number(0.1...50), "1 = the subject fills the frame, 2 = twice as close"),
        "x": (.number(-1...1), "camera shift to the right, in half frame widths"),
        "y": (.number(-1...1), "camera shift up, in half frame heights"),
        "lens": (.number(10...400), "focal length in mm"),
        "margin": (.number(0.5...4), "space around the subject"),
        "camera": (.text(nil), "a camera of the file by name, `file` = its active one, `auto` = a new one"),
        "turn": (.number(-1440...1440), "orbit: degrees over the shot; 360 loops"),
        "amount": (.number(0.1...20), "push: how much closer; slide: half frame widths; explode: how far apart"),
        "rise": (.number(-5...5), "slide: half frame widths upwards"),
        "move": (.text(["none", "orbit", "push", "slide"]), "camera move of an explode, buildup or custom shot"),
        "reverse": (.flag, "explode: assemble instead"),
        "hold": (.number(0...0.9), "explode, buildup: part of the shot that rests at the end"),
        "direction": (.text(["out", "x", "y", "z"]), "explode: away from the centre or along one axis"),
        "stagger": (.number(0...1), "explode: 0 = all parts together, 1 = one after another"),
        "light": (.number(0...20), "brightness of the lights"),
        "reflections": (.number(0...20), "brightness of the reflections"),
        "lights": (.text(["file", "studio"]), "the file's own lights, or new studio lights"),
        "floor": (.text(["auto", "keep", "hide"]), "backdrop planes; auto hides bare ones"),
        "hide": (.list, "objects or collections to leave out, comma-separated"),
        "only": (.flag, "show nothing but the subject"),
        "material": (.materials, "`all=house`, or object or material name = copper, steel, white, glass, #rrggbb…; comma-separated"),
        "dof": (.flag, "background blur"),
        "play": (.flag, "play the file's own animation during the shot"),
        "from": (.number(0...1e6), "first frame of the file's animation"),
        "speed": (.number(0.01...100), "speed of the file's animation"),
        "frame": (.number(-1e6...1e6), "pose: the frame of the file to show"),
        "compositor": (.flag, "keep the file's compositor"),
    ]

    public static var help: [String] {
        keys.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.help)" }
    }

    /// `values` with `items` (`key=value`) applied; an empty value removes a setting. `custom` shots take any key.
    public static func applying(_ items: [String], to values: [String: JSONValue], shot: String) throws(PipelineError) -> [String: JSONValue] {
        var out = values
        for item in items {
            guard let split = item.firstIndex(of: "="), split != item.startIndex else { throw .user("'\(item)' must look like key=value") }
            let key = String(item[..<split]), text = String(item[item.index(after: split)...]).trimmingCharacters(in: .whitespaces)
            let stored = key == "material" ? "materials" : key
            guard let known = keys[key] else {
                guard shot == "custom" else { throw .user("unknown setting '\(key)' (use \(keys.keys.sorted().joined(separator: ", ")))") }
                out[key] = text.isEmpty ? nil : loose(text)
                continue
            }
            out[stored] = text.isEmpty ? nil : try parse(text, key: key, kind: known.kind, before: out[stored])
        }
        return out
    }

    private static func parse(_ text: String, key: String, kind: Kind, before: JSONValue?) throws(PipelineError) -> JSONValue {
        switch kind {
        case .number(let range):
            guard let n = Double(text), n.isFinite, range.contains(n) else {
                throw .user("\(key) must be a number from \(Format.number(range.lowerBound)) to \(Format.number(range.upperBound))")
            }
            return .number(n)
        case .flag:
            guard let on = AgentField.flag(text) else { throw .user("\(key) must be on or off") }
            return .bool(on)
        case .text(let allowed):
            guard allowed?.contains(text) ?? true else { throw .user("\(key) must be \(allowed?.joined(separator: ", ") ?? "")") }
            return .string(text)
        case .list: return .array(list(text).map { .string($0) })
        case .materials:
            if text == "house" || text == "all=house" { return .string("house") }
            var map = before?.objectValue ?? [:]
            for pair in list(text) {
                let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { throw .user("material must look like material=Coils=copper") }
                map[parts[0]] = .string(parts[1])
            }
            return .object(map)
        }
    }

    private static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// A value for a custom script: number, on/off or text.
    private static func loose(_ text: String) -> JSONValue {
        if let n = Double(text), n.isFinite { return .number(n) }
        if text == "true" || text == "on" { return .bool(true) }
        if text == "false" || text == "off" { return .bool(false) }
        return .string(text)
    }

    static func check(_ recipe: BlenderRecipe) throws(PipelineError) {
        guard shots.contains(recipe.shot) else { throw .user("unknown shot '\(recipe.shot)' (use \(shots.joined(separator: ", ")))") }
        guard looks.contains(recipe.look) else { throw .user("look must be studio or file") }
        guard backgrounds.contains(recipe.background) else { throw .user("background must be dark, transparent or file") }
        guard (recipe.shot == "custom") == (recipe.script != nil) else { throw .user("a custom shot needs --script, and only a custom shot takes one") }
        guard recipe.duration.isFinite, recipe.duration > 0, recipe.duration <= 120 else { throw .user("a shot is up to 120 seconds long") }
    }
}
