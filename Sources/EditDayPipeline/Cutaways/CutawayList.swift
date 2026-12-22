import EditDayCore
import Foundation

public struct CutawayListSummary: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var kind: String
        public var range: String
        public var asset: String?
        /// Output seconds; nil when the cutaway is not rendered.
        public var outputStart: Double?
        public var outputEnd: Double?
    }

    public var cutaways: [Item]
    /// Cutaways the render will skip, with the reason.
    public var dropped: [DroppedCutaway]
    public var warnings: [String]

    /// Problems first, so the 30-line output cap never hides them.
    public var humanLines: [String] {
        if cutaways.isEmpty { return ["no cutaways; add one with eday cutaway add, or see eday cutaways suggest"] }
        var lines = dropped.map { "not rendered: \($0.note) [\($0.reason.rawValue)]" }
        lines += warnings.map { "warning: \($0)" }
        lines += cutaways.map { c in
            let out = if let a = c.outputStart, let b = c.outputEnd {
                "\(Format.number(a, 2))–\(Format.number(b, 2)) s"
            } else { "not rendered" }
            return "\(c.id)  \"\(TimelineItem.short(c.name))\"  \(c.kind)  \(c.range)  \(out)  \(c.asset ?? "-")"
        }
        return lines
    }
}

/// `eday cutaway list`: project cutaways joined with what the timeline builder will actually render.
public struct CutawayList: Sendable {
    public init() {}

    public func run(projectDir: URL) throws(PipelineError) -> CutawayListSummary {
        let inputs = try RenderInputs.load(projectDir: projectDir)
        let rendered = Dictionary(inputs.timeline.cutaways.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var warnings: [String] = []
        let items = inputs.project.cutaways.map { c in
            if let asset = c.asset, !FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(asset).path) {
                warnings.append("cutaway \(c.id): asset file \(asset) is missing")
            }
            if c.kind == .motion, let warning = Self.motionWarning(c, inputs: inputs, projectDir: projectDir) {
                warnings.append(warning)
            }
            let r = rendered[c.id]
            return CutawayListSummary.Item(
                id: c.id, name: c.title, kind: c.kind.rawValue, range: "\(Self.describe(c.start))–\(Self.describe(c.end))", asset: c.asset,
                outputStart: r?.outputStart, outputEnd: r?.outputEnd)
        }
        return CutawayListSummary(cutaways: items, dropped: inputs.detailed.droppedCutaways, warnings: warnings)
    }

    static func motionWarning(_ c: Cutaway, inputs: RenderInputs, projectDir: URL) -> String? {
        let pipeline = MotionPipeline()
        do throws(PipelineError) {
            let piece = try MotionPieces.resolve(c, inputs: inputs, projectDir: projectDir,
                                                 templates: pipeline.templatesDirectory, backend: pipeline.renderer.backend)
            guard piece.hash != c.params?["hash"]?.stringValue else { return nil }
            return "cutaway \(c.id): motion render is stale; run eday motion render \(c.id)"
        } catch {
            return "cutaway \(c.id): motion piece cannot render: \(error.message)"
        }
    }

    static func describe(_ anchor: Anchor) -> String {
        switch anchor {
        case .word(let i): "w\(i)"
        case .t(let t): "t\(Format.number(t, 2))"
        }
    }
}
