import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation

/// What became of a style on one video.
public struct StyleReport: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var part: StylePart
        /// What was done, in words; nil when nothing was.
        public var applied: String?
        /// Why nothing was done, or what is missing.
        public var note: String?

        public init(part: StylePart, applied: String? = nil, note: String? = nil) { self.part = part; self.applied = applied; self.note = note }
    }

    public var style: String
    public var items: [Item] = []
    /// What was done to get there: clips put on the timeline, words heard.
    public var steps: [String] = []
    /// Project version afterwards.
    public var version: Int
    public var changed = false
    public var seconds: Double = 0

    public init(style: String, version: Int, steps: [String] = [], items: [Item] = [], changed: Bool = false) {
        self.style = style; self.version = version; self.steps = steps; self.items = items; self.changed = changed
    }

    mutating func did(_ part: StylePart, _ text: String, note: String? = nil) { items.append(Item(part: part, applied: text, note: note)) }
    mutating func skipped(_ part: StylePart, _ why: String) { items.append(Item(part: part, note: why)) }

    public var humanLines: [String] {
        [changed ? "edited in style \"\(style)\": \(Format.number(seconds, 1)) s (v\(version))" : "style \"\(style)\": nothing changed"] + steps.map { "  " + $0 }
            + items.map { item in
                "  \(item.part.rawValue): " + (item.applied.map { $0 + (item.note.map { " (\($0))" } ?? "") } ?? "not applied, \(item.note ?? "")")
            }
    }
}

/// Edits a video in a creator style (ADR 0060). Footage that is not edited yet is put on the timeline, transcribed and rough
/// cut first; an edited video only changes its looks. The edit is one version: what was heard is kept when it is undone.
public struct ApplyStyle: Sendable {
    /// What it is doing, and how far that is when that is known.
    public typealias Progress = @Sendable (_ step: String, _ done: Double?) -> Void

    public var paths: EditDayPaths
    public var transcribe: Transcribe
    public var roughcut: PlanRoughcut
    var motion = MotionPipeline()
    var isInstalled: @Sendable (String) -> Bool = CaptionFonts.isInstalled

    public init(paths: EditDayPaths, transcribe: Transcribe? = nil, roughcut: PlanRoughcut? = nil) {
        self.paths = paths
        self.transcribe = transcribe ?? Transcribe(paths: paths)
        self.roughcut = roughcut ?? PlanRoughcut(paths: paths)
    }

    /// Nothing was cut or put over it yet: footage beside an empty timeline, or whole recordings on it.
    public static func isUnedited(_ project: Project) -> Bool {
        var bare = project
        bare.cuts = []
        guard bare.canStartAutomaticEdit, project.captions.manual.isEmpty else { return false }
        let lengths = ProjectSession.durations(project)
        return Set(project.cuts.map(\.source)).count == project.cuts.count && project.cuts.allSatisfy { cut in
            cut.freeze == nil && cut.effectiveSpeed == 1 && cut.ramp == nil && cut.in < 0.05 && cut.out > (lengths[cut.source] ?? .infinity) - 0.05
        }
    }

    /// The parts that are applied when nobody says otherwise: an edited video keeps its cuts and its shape.
    public static func usualParts(for project: Project) -> Set<StylePart> {
        isUnedited(project) ? Set(StylePart.allCases) : Set(StylePart.allCases).subtracting([.pacing, .format])
    }

    /// The usual parts, changed as asked: `only` these, or all `without` those. `recut` = cut an edited video again too.
    public static func parts(only: Set<StylePart>? = nil, without: Set<StylePart> = [], recut: Bool = false, projectDir: URL) throws(PipelineError) -> Set<StylePart> {
        let project = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).load() }
        return (only ?? usualParts(for: project)).union(recut ? [.pacing] : []).subtracting(without)
    }

    /// `parts` nil = the usual ones. With `.pacing` an edited video is cut again. `expected`: refused when the project moved on since.
    public func run(_ style: CreatorStyle, parts asked: Set<StylePart>? = nil, projectDir: URL, expected: EditBase? = nil,
                    progress: Progress? = nil) async throws(PipelineError) -> StyleReport {
        let store = ProjectStore(directory: projectDir)
        var base = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        if let expected, EditBase(base) != expected { throw ProjectSession.staleEdit }
        let fresh = Self.isUnedited(base.project), usual = Self.usualParts(for: base.project), parts = asked ?? usual
        var report = StyleReport(style: style.name, version: base.version), project = base.project

        let clips = try Self.clips(of: project)
        if project.cuts.isEmpty, project.timelineCleared == true { report.steps.append("put \(counted(clips.count, "clip")) on the timeline, in the order they were added") }
        let left = fresh ? Self.footage(project).filter { source in !clips.contains { $0.source == source.id } } : []
        if !left.isEmpty { report.steps.append("left \(left.map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")) off the timeline: added as other footage, not as the recording") }
        (project.cuts, project.timelineCleared) = (clips, nil)

        // 1. Words, for the cut and the captions. An own version: hearing them takes minutes, so an undo keeps them.
        var words = Self.words(projectDir), deaf: String?
        if parts.contains(.pacing) || (fresh && parts.contains(.captions)), !Self.covers(words, project) {
            progress?("Transcribing", 0)
            do throws(PipelineError) {
                let heard = try await listen(to: clips, whole: fresh, project: project, projectDir: projectDir) { progress?("Transcribing", $0) }
                report.steps.append("heard \(counted(heard.words, "word"))" + (heard.language.map { ", \(SpeechLanguage(stored: $0).name)" } ?? ""))
            } catch {
                try Self.stop()
                deaf = error.message
            }
            let before = base.project
            base = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
            guard base.project.cuts == before.cuts, base.project.sources == before.sources else { throw ProjectSession.staleEdit }
            project = base.project
            (project.cuts, project.timelineCleared) = (clips, nil)
            words = Self.words(projectDir)
            report.version = base.version
        }

        // 2. Everything else on one project in memory, saved once.
        var pictures = Redraw()
        for part in StylePart.allCases {
            try Self.stop()
            guard parts.contains(part) else {
                report.skipped(part, !usual.contains(part) ? Self.kept(part) : "switched off")
                continue
            }
            guard style.parts.known.contains(part) || (part == .pacing) else {
                report.skipped(part, "the style says nothing about it")
                continue
            }
            // A part that fails leaves the project as the part before it did.
            var next = project
            do throws(PipelineError) {
                switch part {
                case .pacing: try await cut(&next, style.parts.pacing, words, deaf: deaf, projectDir, &report, progress)
                case .format: try reshape(&next, style.parts.format, projectDir, &report, &pictures)
                case .framing: try await frame(&next, style.parts.framing, projectDir, &report, progress)
                case .transitions: join(&next, style.parts.transitions, &report)
                case .captions: try caption(&next, style.parts.captions, words, &report)
                case .overlays: overlay(&next, style.parts.overlays, &report, &pictures)
                case .color: try color(&next, style.parts.color, projectDir, &report)
                case .audio: sound(&next, style.parts.audio, &report)
                }
                project = next
            } catch {
                try Self.stop()
                report.skipped(part, error.message)
            }
        }

        // Last: a jump cut under a transition needs no change of size.
        if parts.contains(.framing), style.parts.framing != nil {
            var next = project
            do throws(PipelineError) {
                try await punch(&next, style.parts.framing, projectDir, &report, progress)
                project = next
            } catch {
                try Self.stop()
                report.add(.framing, nil, note: "nothing shown closer: \(error.message)")
            }
        }

        report.seconds = TimelineMap(cuts: project.cuts).duration
        guard project != base.project else { return report }
        try Self.stop()
        let edited = project, was = base, line = "edited in style \"\(style.name)\""
        do throws(StoreError) {
            report.version = try store.save(edited, expectedVersion: was.version, expectedDigest: was.digest, command: "style", summary: line).version
        } catch {
            switch error {
            case .conflict, .modifiedExternally: throw ProjectSession.staleEdit
            default: throw .store(error)
            }
        }
        report.changed = true
        await redraw(pictures, projectDir, &report, progress)
        return report
    }

    // MARK: - Getting there

    private static func stop() throws(PipelineError) {
        if Task.isCancelled { throw .user("Stopped. The timeline is as it was.") }
    }

    private static func kept(_ part: StylePart) -> String {
        part == .pacing ? "the video is edited already, so its cuts stay" : "the video is edited already, so its shape stays"
    }

    /// What plays now, or everything that was added when the timeline is empty.
    static func clips(of project: Project) throws(PipelineError) -> [Cut] {
        let now = TimelineBuilder.effectiveCuts(project)
        guard now.isEmpty else { return now }
        let footage = footage(project)
        guard !footage.isEmpty else { throw .user("There is no footage yet. Add the recording first.") }
        var bare = project
        bare.audioMix = nil
        return try ApplyCutList.apply(CutList(version: project.version, cuts: footage.map { .init(source: $0.id, in: 0, out: $0.duration) }), to: bare).cuts
    }

    private static func footage(_ project: Project) -> [Source] {
        project.sources.filter { source in
            let isSound = source.hasAudio == true && source.fps == nil && source.display == nil
            return !isSound && source.duration > 0 && source.blender == nil && !source.path.hasPrefix("media/reversed/")
        }
    }

    private static func words(_ dir: URL) -> WordTranscript? {
        try? TranscriptFiles.read(WordTranscript.self, dir.appendingPathComponent(TranscriptFiles.wordsFile))
    }

    /// Whether every clip with sound was heard.
    static func covers(_ words: WordTranscript?, _ project: Project) -> Bool {
        guard let words, !words.words.isEmpty else { return false }
        let heard = Set(words.words.compactMap { $0.source ?? words.source })
        let silent = Set(project.sources.filter { $0.hasAudio == false }.map(\.id))
        return heard.isEmpty || Set(project.cuts.map(\.source)).subtracting(silent).isSubset(of: heard)
    }

    /// Always on this Mac, whatever `eday transcribe` uses: nobody was asked about paying.
    private func listen(to clips: [Cut], whole: Bool, project: Project, projectDir: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws(PipelineError) -> TranscribeSummary {
        let chosen = (try? Config.load(paths: paths))?.speechEngine, engine = chosen == "apple" ? "apple" : "whisper"
        if whole, clips.count == 1, let only = clips.first, project.audioMix?.tracks.isEmpty != false {
            return try await transcribe.run(engine: engine, source: only.source, projectDir: projectDir, progress: progress)
        }
        return try await transcribe.runTimeline(engine: engine, clips: clips, projectDir: projectDir, progress: progress)
    }

    // MARK: - After it

    /// Graphics whose drawing changed.
    struct Redraw { var ids: [String] = [] }

    /// Their pictures are no part of the project; the export draws what is still missing.
    private func redraw(_ pictures: Redraw, _ dir: URL, _ report: inout StyleReport, _ progress: Progress?) async {
        for (n, id) in pictures.ids.enumerated() where !Task.isCancelled {
            do throws(PipelineError) {
                _ = try await motion.prepare(projectDir: dir, id: id) { progress?("Drawing graphics", (Double(n) + $0) / Double(pictures.ids.count)) }
            } catch { report.steps.append("\(id) is not drawn yet: \(error.message)") }
        }
    }
}
