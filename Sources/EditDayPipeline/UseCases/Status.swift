import EditDayCore
import Foundation

public struct StatusSummary: Codable, Sendable, Equatable {
    public struct SourceLine: Codable, Sendable, Equatable {
        public var id: String
        public var path: String
        public var role: String
        public var width: Int?
        public var height: Int?
        public var rotation: Int
        public var duration: Double
        public var fps: Double?
        public var hasAudio: Bool?
        public var present: Bool
    }

    public var id: String
    public var title: String
    public var layout: String
    /// "9:16, 1080×1920, 30 fps".
    public var format: String
    public var version: Int
    public var path: String
    public var sources: [SourceLine]
    public var transcript: String
    public var cuts: Int
    public var cutaways: Int
    public var warnings: [String]

    public var humanLines: [String] {
        var lines = ["\(id) — \(title)", "layout \(layout)  format \(format)  v\(version)  \(path)"]
        if sources.isEmpty { lines.append("sources: none") }
        for s in sources {
            let size = Format.size(s.width, s.height)
            let fps = s.fps.map { ", \(Format.number($0)) fps" } ?? ""
            lines.append("  \(s.id) \(s.role) \(size), rot \(Format.rotation(s.rotation)), \(Format.number(s.duration, 1)) s\(fps)  \(s.path)")
        }
        lines.append("transcript: \(transcript)")
        lines.append("cuts: \(cuts)  cutaways: \(cutaways)")
        for w in warnings { lines.append("warning: \(w)") }
        if lines.count > 30 {
            return Array(lines.prefix(29)) + ["… more details available with --json"]
        }
        return lines
    }
}

public struct Status: Sendable {
    public init() {}

    /// `paths`: also says what the phone sent that is not here yet.
    public func run(projectDir: URL, paths: EditDayPaths? = nil) throws(PipelineError) -> StatusSummary {
        let store = ProjectStore(directory: projectDir)
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        var warnings: [String] = []
        if let rate = AgentEdits.offer(project) {
            warnings.append("the footage is \(rate.title) fps, the video \(Format.number(project.format.fps)); eday format --fps \(rate.title) uses the footage's")
        }
        if project.sources.isEmpty { warnings.append("no sources; run eday ingest <files>") }
        let lines = project.sources.map { s -> StatusSummary.SourceLine in
            let present = FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(s.path).path)
            if !present { warnings.append("source \(s.id) missing on disk: \(s.path)") }
            return .init(
                id: s.id, path: s.path, role: s.role.rawValue, width: s.display?.width, height: s.display?.height,
                rotation: s.rotation, duration: s.duration, fps: s.fps, hasAudio: s.hasAudio, present: present)
        }
        if let paths, let more = InboxNote.warning(project: project.id, paths: paths) { warnings.append(more) }
        return StatusSummary(
            id: project.id, title: project.title, layout: project.layout.rawValue, format: AgentEdits.line(project.format), version: project.version,
            path: projectDir.standardizedFileURL.path, sources: lines,
            transcript: project.transcript.map { "\($0.engine) (\($0.file))" } ?? "none",
            cuts: project.cuts.count, cutaways: project.cutaways.count, warnings: warnings)
    }
}
