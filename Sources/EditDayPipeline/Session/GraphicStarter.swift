import EditDayCore
import EditDayGraphics
import Foundation

/// An animated graphic as the Graphics panel adds it: a template with sample content to write over. Text cards have
/// their own presets (`TextCardPreset`).
public struct GraphicStarter: Sendable, Equatable, Identifiable {
    public var id: String { template }
    public var template: String
    public var name: String
    public var hint: String
    public var symbol: String
    public var seconds: Double
    var values: JSONValue

    var params: JSONValue { .object(["template": .string(template), "backdrop": .string("scrim"), "values": values]) }

    public static let all: [GraphicStarter] = [
        .init(template: "labeled-diagram", name: "Labeled picture", hint: "A picture with up to four labels", symbol: "tag", seconds: 4,
              values: ["title": "How it works", "icon": "chip", "labels": ["Input", "Output"]]),
        .init(template: "timeline", name: "Timeline", hint: "Up to four events in order", symbol: "calendar", seconds: 5,
              values: ["title": "What happened", "events": [["when": "1", "what": "First"], ["when": "2", "what": "Then"], ["when": "3", "what": "Now"]]]),
        .init(template: "transfer", name: "Transfer", hint: "Something moves from one thing to another", symbol: "arrow.right", seconds: 4,
              values: ["from": "Phone", "to": "Tower", "fromIcon": "phone", "toIcon": "tower", "item": "Data"]),
        .init(template: "counter", name: "Counter", hint: "A number that counts up", symbol: "number", seconds: 4,
              values: ["to": 100, "unit": "%"]),
        .init(template: "equation-build", name: "Equation", hint: "A formula, one part at a time", symbol: "function", seconds: 4,
              values: ["title": "Ohm's law", "terms": ["V", "=", "I", "×", "R"]]),
        .init(template: "challenge-response", name: "Secret check", hint: "How a phone proves who it is", symbol: "lock", seconds: 6,
              values: ["challenge": "4821", "response": "9037"]),
    ]
}

extension ProjectSession {
    /// The settings `useLook` copies.
    public static let sharedColors = ["color", "accentColor", "lineColor"]

    /// Gives every other animated graphic the colors of `id`, as far as it has such settings of its own. Those on
    /// `locked` tracks stay. Returns the changed ones, which need rendering. One edit, command `graphic-colors`.
    public func useLook(of id: String, locked: Set<Int> = [],
                        expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, changed: [String]) {
        let dir = directory
        let before = snapshot.project.cutaways
        let after = try await edit(command: "graphic-colors", expected: expected) { project, _ throws(PipelineError) in
            func settings(_ c: Cutaway) -> [String: JSONValue] {
                let schema = (try? MotionSettings.schema(params: c.params, projectDir: dir)) ?? nil
                return schema?["properties"]?.objectValue ?? [:]
            }
            guard let model = project.cutaways.first(where: { $0.id == id && $0.kind == .motion }) else { throw .user("Choose a graphic first.") }
            let own = settings(model)
            let colors = Self.sharedColors.reduce(into: [String: JSONValue]()) { out, name in
                out[name] = model.params?["values"]?[name] ?? own[name]?["default"]
            }
            var changed = 0
            for i in project.cutaways.indices where project.cutaways[i].kind == .motion && project.cutaways[i].id != id && !locked.contains(project.cutaways[i].lane) {
                let known = settings(project.cutaways[i])
                var params = project.cutaways[i].params?.objectValue ?? [:], values = params["values"]?.objectValue ?? [:]
                let old = values
                for (name, color) in colors where known[name] != nil && (values[name] ?? known[name]?["default"]) != color { values[name] = color }
                guard values != old else { continue }
                params["values"] = .object(values)
                project.cutaways[i].params = .object(params)
                changed += 1
            }
            guard changed > 0 else { throw .user("Every other graphic already has these colors, or none it could take.") }
            return "colors of \(id) in \(changed) other graphic\(changed == 1 ? "" : "s")"
        }
        return (after, after.project.cutaways.filter { new in before.first { $0.id == new.id }?.params != new.params }.map(\.id))
    }
}
