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
    /// Adds a 3 s `text-card` motion cutaway at output time `time`, on a free graphics track if there is one, as one strict history version
    /// (command `text-add`). The piece is validated against the template; the cached render is made afterwards
    /// (`MotionPipeline.prepare`). Returns the new cutaway's id with the snapshot.
    public func addTextCard(_ preset: TextCardPreset, text: String, at time: Double,
                            expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, id: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw .user("Type the text first.") }
        let params = await TextCard.fitted(TextCard.fresh(preset.params(text: clean), inputs: content.inputs), inputs: content.inputs, projectDir: directory)
        return try await placeMotion(params, length: 3, at: time, command: "text-add",
                                     what: "text card", title: "\"\(clean.prefix(40))\"", expected: expected)
    }

    /// Changes the values of a text card and moves it by `x` and `y` (canvas fractions), with all its position keyframes, as one undo step.
    @discardableResult
    public func setTextBox(id: String, params: JSONValue, movedBy x: Double, _ y: Double = 0, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let dir = directory
        return try await edit(command: "text-box", expected: expected) { project, content throws(PipelineError) in
            let i = try Self.cutawayIndex(id, in: project)
            var card = project.cutaways[i]
            guard TextCard.isCard(card) else { throw .user("\(id) is not a text card") }
            card.params = params
            if x != 0 || y != 0 {
                if card.transformKeyframes?.isEmpty == false {
                    card.transformKeyframes = card.transformKeyframes?.map { key in
                        var key = key
                        key.transform.x += x
                        key.transform.y += y
                        return key
                    }
                } else {
                    var transform = card.transform ?? OverlayTransform()
                    transform.x += x
                    transform.y += y
                    card.transform = transform.isIdentity ? nil : transform
                }
                guard ([card.transform].compactMap(\.self) + (card.transformKeyframes ?? []).map(\.transform)).allSatisfy(\.isValid) else {
                    throw .user(PictureLimits.transform)
                }
            }
            var inputs = content.inputs
            inputs.project = project
            _ = try MotionPieces.resolve(card, inputs: inputs, projectDir: dir, templates: MotionRenderers.templatesDirectory,
                                         backend: MotionRenderers.defaultBackend)
            project.cutaways[i] = card
            return "text box of \(id)"
        }
    }

    /// Adds an animated graphic from a template with sample content at `time`, on the first free graphics track.
    /// Command `graphic-add`.
    public func addGraphic(_ starter: GraphicStarter, at time: Double,
                           expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, id: String) {
        try await placeMotion(starter.params, length: starter.seconds, at: time, command: "graphic-add",
                              what: "graphic", title: starter.name, freeTrack: true, expected: expected)
    }

    private func placeMotion(_ params: JSONValue, length: Double, at time: Double, command: String, what: String, title: String,
                             freeTrack: Bool = false, expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, id: String) {
        guard time.isFinite else { throw .user("Invalid start time.") }
        let dir = directory
        let tracks = try await io.run { () throws(PipelineError) in EditorTrackState.load(directory: dir) }
        let snapshot = try await edit(command: command, expected: expected) { project, content throws(PipelineError) in
            let total = content.duration
            guard total > 0 else { throw .user("Import footage first.") }
            let length = min(length, total)
            let start = max(0, min(time, total - length)), end = start + length
            // The card is placed by its output range (manualRange); the source anchors are only a fallback, so
            // it may start in a gap or run past the end of the footage.
            let from = content.map.sourceTime(forOutput: start + 0.001)?.time ?? 0
            let to = content.map.sourceTime(forOutput: end - 0.001)?.time ?? from
            let id = CutawayEdit.nextID(project.cutaways)
            var c = Cutaway(id: id, start: .t(from), end: .t(max(from, to)), kind: .motion, params: params)
            c.manualRange = start...end
            let open = [0, 1].filter { !tracks.locked.contains($0) && !tracks.hidden.contains($0) }
            guard let first = open.first else { throw .user("G1 and G2 are locked or hidden. Unlock or show one of them first.") }
            let taken = Set(content.editing.cutaways.filter { $0.outputStart < end - 1e-3 && $0.outputEnd > start + 1e-3 }.map(\.lane))
            if let lane = open.first(where: { !taken.contains($0) }) {
                c.lane = lane
            } else if freeTrack {
                let names = open.map(Cutaway.laneName).joined(separator: " and ")
                throw .user("\(names) already \(open.count == 1 ? "has" : "have") something here. Move the playhead and add it again.")
            } else { c.lane = first }
            var inputs = content.inputs
            inputs.project = project
            inputs.project.cutaways.append(c)
            let piece = try MotionPieces.resolve(c, inputs: inputs, projectDir: dir,
                                                 templates: MotionRenderers.templatesDirectory,
                                                 backend: MotionRenderers.defaultBackend)
            project.cutaways.append(MotionPipeline.stamped(c, piece: piece))
            return "\(what) \(id): \(title) at \(String(format: "%.2f", start)) s"
        }
        guard let id = snapshot.project.cutaways.last?.id else { throw .user("the \(what) was not saved") }
        return (snapshot, id)
    }
}
