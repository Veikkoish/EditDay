import EditDayCore
import Foundation

/// An explicit edit: which source ranges play, in order, and which recordings follow them.
public struct CutList: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var source: String
        public var `in`: Double
        public var out: Double
        /// What is said; shown in the plan only.
        public var note: String?
        public init(source: String, in: Double, out: Double, note: String? = nil) {
            self.source = source; self.in = `in`; self.out = out; self.note = note
        }
    }

    /// Links one imported recording to a camera source, so its sound follows every cut of that source.
    public struct Link: Codable, Sendable, Equatable {
        public var source: String
        /// Source time of recording time 0 (negative when the recording started before the clip).
        public var offset: Double
        public init(source: String, offset: Double) { self.source = source; self.offset = offset }
    }

    public struct Audio: Codable, Sendable, Equatable {
        /// Id of the audio track to link. Its other settings (level, fades) are kept.
        public var track: UUID
        public var links: [Link]
        public var muteCamera: Bool?
        public init(track: UUID, links: [Link], muteCamera: Bool? = nil) {
            self.track = track; self.links = links; self.muteCamera = muteCamera
        }
    }

    /// Project version the list was planned from. Applying to any other version is refused.
    public var version: Int
    public var cuts: [Item]
    public var audio: Audio?
    public init(version: Int, cuts: [Item], audio: Audio? = nil) {
        self.version = version; self.cuts = cuts; self.audio = audio
    }
}

public struct CutListSummary: Codable, Sendable, Equatable {
    public var cuts: Int
    public var duration: Double
    public var linkedTracks: Int
    public var dryRun: Bool
    public var version: Int?
    public var plan: [String]

    public var humanLines: [String] {
        plan.prefix(27) + [
            "cutlist\(dryRun ? " (dry run)" : ""): \(cuts) cuts, \(Format.number(duration, 1)) s, \(linkedTracks) linked audio tracks",
        ] + (version.map { ["wrote project.json (v\($0))"] } ?? [])
    }
}

/// Replaces the cuts, and optionally relinks one recording, as a single undoable version (command "cutlist").
public struct ApplyCutList: Sendable {
    public init() {}

    public func run(_ list: CutList, dryRun: Bool = false, projectDir: URL) throws(PipelineError) -> CutListSummary {
        let store = ProjectStore(directory: projectDir)
        let base = try wrapStore { () throws(StoreError) in try store.loadSnapshot() }
        guard base.version == list.version else {
            throw .user("the cut list was planned from v\(list.version) but the project is at v\(base.version); re-plan it")
        }
        let project = try Self.apply(list, to: base.project)
        let map = TimelineMap(cuts: project.cuts)
        var summary = CutListSummary(
            cuts: project.cuts.count, duration: map.duration, linkedTracks: list.audio?.links.count ?? 0, dryRun: dryRun,
            plan: zip(map.entries, list.cuts).map { entry, item in
                "\(Format.timestamp(entry.outputStart)) \(item.source) \(Format.number(entry.sourceIn, 2))–"
                    + "\(Format.number(entry.sourceOut, 2))" + (item.note.map { "  \($0)" } ?? "")
            })
        guard !dryRun else { return summary }
        let saved = try wrapStore { () throws(StoreError) in
            try store.save(project, expectedVersion: base.version, expectedDigest: base.digest, command: "cutlist",
                           summary: "\(counted(project.cuts.count, "cut")), \(Format.number(map.duration, 1)) s")
        }
        summary.version = saved.version
        return summary
    }

    /// Pure edit. Ranges snap to the project's frame grid; pieces play back to back.
    static func apply(_ list: CutList, to base: Project) throws(PipelineError) -> Project {
        guard !list.cuts.isEmpty else { throw .user("the cut list is empty") }
        // Output-time items would silently point at other material after a full recut.
        guard base.captions.manual.isEmpty, !base.cutaways.contains(where: { $0.manualRange != nil }) else {
            throw .user("the project has overlays or captions placed by hand; apply a cut list before adding those")
        }
        let grid = FrameGrid(fps: base.format.fps)
        let durations = Dictionary(base.sources.map { ($0.id, $0.duration) }, uniquingKeysWith: { a, _ in a })
        var project = base
        project.cuts = []
        for (i, item) in list.cuts.enumerated() {
            guard let duration = durations[item.source] else { throw .user("cut \(i + 1): no source '\(item.source)'") }
            guard item.in.isFinite, item.out.isFinite, item.in >= 0, item.out <= duration + 1e-6 else {
                throw .user("cut \(i + 1): \(item.in)–\(item.out) is outside source '\(item.source)' (0–\(duration))")
            }
            if let source = base.sources.first(where: { $0.id == item.source }), source.hasAudio == true, source.fps == nil, source.display == nil {
                throw .user("cut \(i + 1): '\(item.source)' is a sound file without a picture; add it with eday audio add")
            }
            let start = grid.seconds(grid.frame(at: item.in))
            var end = grid.seconds(grid.frame(at: item.out))
            if end > duration { end = grid.seconds(grid.frame(at: item.out) - 1) }
            guard end > start else { throw .user("cut \(i + 1): the range is empty") }
            project.cuts.append(Cut(id: "c\(i + 1)", source: item.source, in: start, out: end))
        }
        project.timelineCleared = nil
        project.timelineEnd = nil
        if let audio = list.audio { try link(audio, durations: durations, project: &project) }
        project.remapSections(from: base)
        return project
    }

    private static func link(_ audio: CutList.Audio, durations: [String: Double],
                             project: inout Project) throws(PipelineError) {
        guard var mix = project.audioMix, let index = mix.tracks.firstIndex(where: { $0.id == audio.track }) else {
            throw .user("no audio track \(audio.track.uuidString)")
        }
        guard !audio.links.isEmpty, Set(audio.links.map(\.source)).count == audio.links.count else {
            throw .user("link the recording to each source once")
        }
        let original = mix.tracks[index]
        var linked: [ProjectAudioTrack] = []
        for link in audio.links {
            guard durations[link.source] != nil, link.offset.isFinite else {
                throw .user("cannot link audio to source '\(link.source)'")
            }
            var track = ProjectAudioTrack(id: linked.isEmpty ? original.id : UUID(), name: original.name,
                                          asset: original.asset, referenceSource: link.source, offset: link.offset)
            track.platforms = original.platforms
            track.licensedPlatforms = original.licensedPlatforms
            track.attribution = original.attribution
            track.sourceDuration = original.sourceDuration
            track.fades = original.fades
            track.level = original.level
            track.duck = original.duck
            track.volumeKeyframes = original.volumeKeyframes
            track.voice = original.voice
            track.effect = original.effect
            linked.append(track)
        }
        mix.tracks.replaceSubrange(index...index, with: linked)
        // Re-linking replaces links from an earlier list; keeping both would play the recording twice.
        let ids = Set(linked.map(\.id))
        mix.tracks.removeAll { $0.asset == original.asset && $0.referenceSource != nil && !ids.contains($0.id) }
        if let mute = audio.muteCamera { mix.camera.muted = mute }
        project.audioMix = mix
    }
}
