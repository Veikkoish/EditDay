import EditDayCore
import EditDayGraphics
import Foundation

/// A text-layer preset (phase 10 S7): the `text-card` motion template with fixed look values.
public struct TextCardPreset: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var hint: String
    public var sample: String
    public var size: Double
    public var position: String
    public var box: Bool
    public var font: String = "rounded"

    public static let all: [TextCardPreset] = [
        .init(name: "Title", hint: "Large, centered", sample: "Your title", size: 120, position: "center", box: false),
        .init(name: "Lower third", hint: "Small, boxed, near the bottom", sample: "Name · role", size: 56, position: "lower-third", box: true),
        .init(name: "Big word", hint: "One large word at the top", sample: "Focus", size: 220, position: "top", box: false),
        .init(name: "Subtitle", hint: "Quiet boxed line near the bottom", sample: "A brief explanation", size: 48, position: "lower-third", box: true, font: "sans"),
        .init(name: "Quote", hint: "Centered serif quotation", sample: "A useful quotation", size: 88, position: "center", box: false, font: "serif"),
        .init(name: "Stat", hint: "Clear monospaced figure", sample: "42 percent", size: 140, position: "center", box: true, font: "mono"),
        .init(name: "Name tag", hint: "Compact name label", sample: "Name · role", size: 48, position: "lower-third", box: true, font: "rounded"),
    ]

    /// `params` of the motion cutaway for `text`.
    public func params(text: String) -> JSONValue {
        .object(["template": .string("text-card"), "backdrop": .string("none"),
                 "values": .object(["text": .string(text), "size": .number(size),
                                    "position": .string(position), "box": .bool(box), "font": .string(font)])])
    }
}

extension ProjectSession {
    /// Adds a 3 s `text-card` motion cutaway at output time `time` as one strict history version (command
    /// `text-add`). The piece is validated against the template; the cached render is made afterwards
    /// (`MotionPipeline.prepare`). Returns the new cutaway's id with the snapshot.
    public func addTextCard(_ preset: TextCardPreset, text: String, at time: Double,
                            expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, id: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw .user("Type the text first.") }
        guard time.isFinite else { throw .user("Invalid start time.") }
        let dir = directory
        let snapshot = try await edit(command: "text-add", expected: expected) { project, content throws(PipelineError) in
            let total = content.duration
            guard total > 0 else { throw .user("Import footage before adding text.") }
            let length = min(3, total)
            let start = max(0, min(time, total - length)), end = start + length
            // The card is placed by its output range (manualRange); the source anchors are only a fallback, so
            // text may start in a gap or run past the end of the footage.
            let first = content.map.sourceTime(forOutput: start + 0.001)?.time ?? 0
            let last = content.map.sourceTime(forOutput: end - 0.001)?.time ?? first
            let id = CutawayEdit.nextID(project.cutaways)
            var c = Cutaway(id: id, start: .t(first), end: .t(max(first, last)), kind: .motion, params: preset.params(text: clean))
            c.manualRange = start...end
            var inputs = content.inputs
            inputs.project = project
            inputs.project.cutaways.append(c)
            let piece = try MotionPieces.resolve(c, inputs: inputs, projectDir: dir,
                                                 templates: MotionRenderers.templatesDirectory,
                                                 backend: MotionRenderers.defaultBackend)
            project.cutaways.append(MotionPipeline.stamped(c, piece: piece))
            return "text card \(id): \"\(clean.prefix(40))\" at \(String(format: "%.2f", start)) s"
        }
        guard let id = snapshot.project.cutaways.last?.id else { throw .user("the text card was not saved") }
        return (snapshot, id)
    }
}
