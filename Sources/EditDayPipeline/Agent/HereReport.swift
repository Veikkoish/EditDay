import EditDayCore
import Foundation

/// What the user points at in the app right now. `eday here`.
public struct HereReport: Codable, Sendable, Equatable {
    public var project: String
    public var title: String
    public var version: Int
    /// Playhead, timeline seconds.
    public var time: Double
    public var playing: Bool
    /// The selection, primary first; or, with nothing selected, what is under the playhead: overlays from the
    /// top lane down, the V1 clip, sound, caption.
    public var items: [TimelineItem]
    public var isSelection: Bool
    /// The mark whose settings are open.
    public var mark: String?
    public var words: String?
    /// What the open Colors panel grades.
    public var grading: [String]?

    static let maxItems = 5, maxMarks = 8

    public var humanLines: [String] {
        var lines = ["EditDay is open: \"\(TimelineItem.short(title))\" v\(version), playhead \(Format.number(time, 2)) s\(playing ? ", playing" : "")",
                     "project: \(project)"]
        if let words { lines.append("selected words: \(words)") }
        if let grading {
            let more = grading.count - Self.maxItems
            lines.append("Colors panel open, grading: " + (grading.isEmpty ? "nothing" : grading.prefix(Self.maxItems).joined(separator: " ")) + (more > 0 ? " +\(more)" : "")
                + " (colors: eday grade --help)")
        }
        if items.isEmpty {
            if words == nil { lines.append("nothing selected, nothing under the playhead") }
            return lines
        }
        lines.append(isSelection ? "selected:" : "nothing selected; under the playhead, top first:")
        for (n, item) in items.prefix(Self.maxItems).enumerated() {
            lines.append("- " + item.line)
            if let settings = item.settingsLine { lines.append("  " + settings) }
            if n == 0, let mark, let open = item.marks.first(where: { $0.id == mark }) {
                lines.append("  selected " + open.line)
            } else if !item.marks.isEmpty {
                let now = item.marks.filter { $0.start <= time && time < ($0.until ?? .infinity) && item.contains(time) }
                lines += now.prefix(Self.maxMarks).map { "  " + $0.line }
                let rest = item.marks.count - min(now.count, Self.maxMarks)
                if rest > 0 { lines.append("  \(rest) more mark\(rest == 1 ? "" : "s") (all: \(item.marks.map(\.id).prefix(20).joined(separator: ", ")))") }
            }
        }
        if items.count > Self.maxItems { lines.append("- and \(items.count - Self.maxItems) more") }
        return lines
    }

    /// Nil when the app is not running with a project open.
    public static func load(paths: EditDayPaths) async throws(PipelineError) -> HereReport? {
        guard let state = EditorUIState.load(paths: paths) else { return nil }
        let dir = URL(fileURLWithPath: state.project, isDirectory: true)
        let opened = try await AgentEdits(projectDir: dir).open()
        return make(state: state, content: opened.content, version: opened.base.version, projectDir: dir)
    }

    public static func make(state: EditorUIState, content: SessionContent, version: Int, projectDir: URL) -> HereReport {
        let all = TimelineReport.make(content: content, version: version, projectDir: projectDir)
        let captions = content.timeline.captions.map { c in
            TimelineItem(kind: "caption", id: c.id, name: SubtitleImport.unwrapped(c.text), lane: "captions", start: c.start, end: c.end, settings: [:], marks: [])
        }
        let selected = state.selected.compactMap { wanted in
            let id = wanted.kind == .picture ? "V1:" + wanted.id : wanted.id
            return (wanted.kind == .caption ? captions : all.items).first { $0.id == id }
        }
        var words: String?
        if let first = state.firstWord, let last = state.lastWord, first <= last, content.transcript.indices.contains(first),
           content.transcript.indices.contains(last) {
            words = "\(first)–\(last) \"" + TimelineItem.short(TextPieces.join(content.transcript[first...last].map(\.text))) + "\""
        }
        // Nobody points at a graphic they cannot see. A hidden V1 clip stays: it is why the picture is black.
        let pointed = selected.isEmpty && words == nil
            ? (all.items + captions).filter { $0.contains(state.time) && ($0.kind == "clip" || $0.settings["hidden"] == nil) } : selected
        let mark = state.mark.flatMap { mark in
            selected.first.flatMap { $0.id == mark.clip && $0.marks.contains { $0.id == mark.id } ? mark.id : nil }
        }
        return HereReport(project: projectDir.path, title: all.title, version: version, time: state.time, playing: state.playing,
                          items: pointed, isSelection: !selected.isEmpty, mark: mark, words: words, grading: state.grading)
    }
}
