import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct MotionFieldTests {
    private func templates() throws -> [MotionTemplateInfo] {
        let all = MotionTemplates.list(in: try #require(MotionRenderers.templatesDirectory))
        #expect(all.count == 7)
        return all
    }

    /// A setting means the same in every graphic, so that the app and the agent can change it in the same way.
    @Test func everyTemplateNamesItsLookTheSame() throws {
        for template in try templates() {
            let properties = try #require(template.schema?["properties"]?.objectValue)
            #expect(properties["color"]?["title"]?.stringValue == "Text color", "\(template.name)")
            for (name, property) in properties {
                #expect(property["title"]?.stringValue != nil, "\(template.name).\(name) has no label")
                let isColor = property["format"]?.stringValue == "color"
                #expect(isColor == (name == "color" || name.hasSuffix("Color")), "\(template.name).\(name)")
                if MotionField.look.contains(name) { #expect(property["default"] != nil, "\(template.name).\(name)") }
            }
            if let width = properties["lineWidth"] {
                #expect(width["minimum"]?.doubleValue == 1 && width["maximum"]?.doubleValue == 24 && properties["lineColor"] != nil)
            }
            let fields = MotionField.all(schema: template.schema, values: [:])
            #expect(fields.count == properties.count, "\(template.name) has a setting the app cannot show")
            let look = fields.filter(\.isLook).map(\.name)
            #expect(Array(fields.map(\.name).suffix(look.count)) == look && look == MotionField.look.filter(look.contains), "\(template.name): \(look)")
        }
    }

    @Test func aPageDeclaresAnyKindOfSetting() throws {
        let schema: JSONValue = ["type": "object", "properties": [
            "fillColor": ["type": "string"], "tone": ["type": "string", "format": "color"], "lineWidth": ["type": "number", "default": 8, "minimum": 1, "maximum": 40],
            "speed": ["type": "integer"], "odd": ["type": "object"], "matrix": ["type": "array", "items": ["type": "array"]]]]
        let fields = MotionField.all(schema: schema, values: ["lineWidth": 12])
        #expect(fields.map(\.name) == ["speed", "fillColor", "tone", "lineWidth"])
        #expect(fields[1].isColor && fields[2].isColor && !fields[0].isColor)
        #expect(fields[3].range == 1...40 && fields[3].text == "12" && fields[3].isSet && !fields[0].isSet)
    }

    @Test func rowsOfTextBecomeAListAndBack() throws {
        let all = try templates()
        let labels = try #require(MotionField.all(schema: all.first { $0.name == "labeled-diagram" }?.schema, values: ["labels": ["a", "b"]])
            .first { $0.name == "labels" })
        #expect(labels.rows == [["a"], ["b"]] && labels.rowLimits == 1...4)
        #expect(labels.value(rows: [["a"], [" "], ["c"]]) == ["a", "c"] && labels.value(rows: [[""]]) == nil)
        let given: JSONValue = [["when": "1991", "what": "first call"]]
        let events = try #require(MotionField.all(schema: all.first { $0.name == "timeline" }?.schema, values: ["events": given]).first { $0.name == "events" })
        #expect(events.columns.map(\.title) == ["When", "What"] && events.rows == [["1991", "first call"]])
        #expect(events.value(rows: events.rows) == given)
    }

    @Test func theInspectorGetsWordsColorAndWidth() throws {
        let templates = MotionPipeline().templates()
        func fields(_ name: String) throws -> [MotionField] {
            MotionField.all(schema: try #require(templates.first { $0.name == name }?.schema), values: [:])
        }
        #expect(MotionField.quick(try fields("timeline")).map(\.name) == ["title", "lineColor", "lineWidth"])
        #expect(MotionField.quick(try fields("text-card")).map(\.name) == ["text", "color", "size", "align"])
        #expect(try fields("text-card").filter { $0.group == .linesAndText }.map(\.name).sorted() == ["align", "font", "position", "size", "width"])
        #expect(MotionField.quick([]).isEmpty)
        #expect(MotionField.behindText(try fields("timeline")).isEmpty)
    }

    /// Everything a preset sets can be changed, and what has no effect now is not shown.
    @Test func theBackgroundAndTheOutlineOfATextAreSettings() throws {
        let schema = MotionPipeline().templates().first { $0.name == "text-card" }?.schema
        func shown(_ values: [String: JSONValue]) -> [String] { MotionField.behindText(MotionField.all(schema: schema, values: values)).map(\.name) }
        #expect(shown(["box": false, "outlineWidth": 0]) == ["box", "outlineWidth"])
        #expect(shown(["box": false, "outlineWidth": 9]) == ["box", "outlineWidth", "outlineColor"])
        #expect(shown(["box": true, "outlineWidth": 0]) == ["box", "boxColor", "boxOpacity", "boxRadius", "boxPadding", "outlineWidth"])
        #expect(shown(["box": true, "outlineWidth": 5]) == TextCard.look)
        let known = Set(MotionField.all(schema: schema, values: [:]).map(\.name))
        for preset in TextCardPreset.all {
            let set = try #require(preset.params(text: "a")["values"]?.objectValue)
            #expect(known.isSuperset(of: set.keys), "\(preset.name)")
        }
    }
}
