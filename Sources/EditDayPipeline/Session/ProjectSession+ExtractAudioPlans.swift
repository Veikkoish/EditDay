import EditDayCore
import EditDayMedia
import Foundation

struct ExtractionPlan {
    var parts: [SoundPart]
    var duration: Double
    var peakRange: ClosedRange<Double>?
    var track: ProjectAudioTrack
    /// The project after the edit.
    var project: Project
}

struct PictureClip {
    var cut: Cut
    var source: Source
    var outputStart: Double
}

struct LinkedSound {
    var track: ProjectAudioTrack
    /// Heard part, in the recording's own time.
    var usable: ClosedRange<Double>
}

extension ProjectSession {
    func overlayPlan(_ id: String, options: AudioExtractionOptions, asset: String,
                             project: Project) async throws(PipelineError) -> ExtractionPlan {
        let item = try overlay(id, in: project), file = try mediaFile(item.asset)
        let end = try await soundEnd(file)
        let shown = Self.visible(item, pictureEnd: await SoundExtractor.pictureEnd(of: file))
        let (range, at) = try Self.placed(options, visible: shown.first...(shown.first + item.duration), outputStart: item.outputStart)
        var parts: [SoundPart] = []
        if options.range != nil || shown.loop == nil {
            parts = Self.part(file, range, end: end)
        } else if let loop = shown.loop {
            // The picture starts over at its end, and its sound with it.
            var position = range.lowerBound, done = 0.0
            let total = range.upperBound - range.lowerBound
            while done < total - 1e-6 {
                let length = min(loop.upperBound - position, total - done)
                parts += Self.part(file, position...(position + length), end: end, at: done)
                done += length
                position = loop.lowerBound
            }
        }
        var next = project
        let index = try Self.cutawayIndex(id, in: next)
        if Self.takesAll(options, of: shown.first...(shown.first + item.duration)), next.cutaways[index].includeAudio == true { next.cutaways[index].includeAudio = false }
        let track = ProjectAudioTrack(id: UUID(), name: Self.soundName(item.asset), asset: asset, referenceSource: nil, offset: at)
        return Self.plan(parts, track: track, project: next)
    }

    func picturePlan(_ id: String, options: AudioExtractionOptions, asset: String,
                             project: Project) async throws(PipelineError) -> ExtractionPlan {
        let clip = try picture(id, in: project), cut = clip.cut
        // A picked part is copied: silencing the whole clip for it would also take the voice.
        let whole = Self.takesAll(options, of: cut.in...cut.out)
        guard cut.effectiveSpeed == 1 else { throw .user("Set the clip's speed back to 1× before extracting its sound.") }
        let (range, at) = try Self.placed(options, visible: cut.in...cut.out, outputStart: clip.outputStart)
        let linked = try await linkedSound(of: clip, project: project)
        var cuts = TimelineBuilder.effectiveCuts(project), next = project
        var track = ProjectAudioTrack(id: UUID(), name: Self.soundName(linked.first?.track.name ?? clip.source.path),
                                      asset: asset, referenceSource: nil, offset: at)
        var parts: [SoundPart] = []
        if linked.isEmpty {
            let file = try mediaFile(clip.source.path)
            parts = Self.part(file, range, end: try await soundEnd(file))
            if let camera = project.audioMix?.camera, !camera.muted { track.level.gainDB = camera.gainDB }
        } else {
            guard !whole || !cuts.contains(where: { $0.id != id && $0.source == cut.source && $0.in < cut.out - 1e-6 && $0.out > cut.in + 1e-6 }) else {
                throw .user("Another clip plays the same part of this recording, so its sound cannot be moved from this clip alone.")
            }
            for sound in linked {
                var part = SoundPart(file: try mediaFile(sound.track.asset), start: range.lowerBound - sound.track.offset,
                                     duration: range.upperBound - range.lowerBound, usable: sound.usable, fades: sound.track.fades)
                // Several recordings become one, so their balance is baked in; a single one keeps its own level.
                if linked.count > 1 { part.gain = sound.track.level.volume }
                parts.append(part)
            }
            if linked.count == 1 { track.level.gainDB = linked[0].track.level.gainDB }
            track.platforms = Self.shared(linked.map(\.track.platforms))
            track.licensedPlatforms = Self.shared(linked.map(\.track.licensedPlatforms))
            let credits = linked.compactMap(\.track.attribution)
            track.attribution = credits.isEmpty ? nil : credits.joined(separator: "\n")
            // `includeAudio` only reaches the camera's own sound, so the linked recordings skip this clip instead.
            let ends = Dictionary(linked.map { ($0.track.id, $0.usable) }, uniquingKeysWith: { first, _ in first })
            if whole { next.audioMix?.tracks = (project.audioMix?.tracks ?? []).flatMap { track in
                ends[track.id].map { Self.removing(cut.in...cut.out, from: track, usable: $0) } ?? [track]
            } }
        }
        if options.normalize { track.level.gainDB = 0 }
        if whole {
            for i in cuts.indices where cuts[i].id == id { cuts[i].includeAudio = false }
            next.cuts = cuts
        }
        return Self.plan(parts, track: track, project: next)
    }

    func filePlan(_ path: String, options: AudioExtractionOptions, asset: String,
                          project: Project) async throws(PipelineError) -> ExtractionPlan {
        let file = try mediaFile(path), end = try await soundEnd(file)
        let track = ProjectAudioTrack(id: UUID(), name: Self.soundName(path), asset: asset, referenceSource: nil, offset: options.at ?? 0)
        return Self.plan(Self.part(file, options.range ?? 0...end, end: end), track: track, project: project)
    }

    func trackPlan(_ id: UUID, options: AudioExtractionOptions, asset: String,
                           project: Project) async throws(PipelineError) -> ExtractionPlan {
        guard let old = project.audioMix?.tracks.first(where: { $0.id == id }) else { throw .user("Track no longer available.") }
        guard old.referenceSource == nil else {
            throw .user("This recording follows a clip. Extract the sound from the clip instead.")
        }
        guard options.clean || options.normalize || options.range != nil else {
            throw .user("This is already an audio track. Choose what to do with its sound.")
        }
        let file = try mediaFile(old.asset), end = try await soundEnd(file), usable = Self.usable(old, end: end)
        var track = Self.copy(old, id: id, asset: asset)
        let parts: [SoundPart]
        var peakRange: ClosedRange<Double>?
        if let range = options.range {
            parts = Self.part(file, range, end: end)
            track.offset = options.at ?? old.offset + range.lowerBound
            track.trimIn = nil
            track.trimOut = nil
        } else {
            // The whole recording, so the clip can still be trimmed longer.
            parts = Self.part(file, 0...end, end: end)
            if let at = options.at { track.offset = at - usable.lowerBound }
            peakRange = usable
        }
        track.sourceDuration = parts.map { $0.at + $0.duration }.max() ?? 0
        var next = project
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project)), tracks = project.audioMix?.tracks ?? []
        let row = AudioLanes.rows(tracks, map: map).firstIndex { $0.contains(id) } ?? 0
        next.audioMix?.tracks = AudioLanes.place(track, row: row, in: tracks, map: map)
        return ExtractionPlan(parts: parts, duration: track.sourceDuration ?? 0, peakRange: peakRange, track: track, project: next)
    }

    /// Adds the new track on the first row that is free where it plays.
    private static func plan(_ parts: [SoundPart], track: ProjectAudioTrack, project: Project) -> ExtractionPlan {
        var track = track, next = project
        let duration = parts.map { $0.at + $0.duration }.max() ?? 0
        track.sourceDuration = duration
        var mix = project.audioMix ?? ProjectAudio()
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project)), rows = AudioLanes.rows(mix.tracks, map: map)
        let mine = AudioLanes.spans(track, map: map)
        let free = rows.firstIndex { row in
            !mix.tracks.filter { row.contains($0.id) }.flatMap { AudioLanes.spans($0, map: map) }.contains { other in
                mine.contains { $0.lowerBound < other.upperBound - 1e-6 && other.lowerBound < $0.upperBound - 1e-6 }
            }
        }
        mix.tracks = AudioLanes.place(track, row: free ?? rows.count, in: mix.tracks + [track], map: map)
        next.audioMix = mix
        return ExtractionPlan(parts: parts, duration: duration, track: track, project: next)
    }

    // MARK: - What is heard

    func overlay(_ id: String, in project: Project) throws(PipelineError) -> RenderTimeline.Cutaway {
        guard project.cutaways.contains(where: { $0.id == id && $0.kind == .video && $0.asset != nil }) else {
            throw .user("Choose a video clip to extract its sound.")
        }
        guard let item = content.timeline.cutaways.first(where: { $0.id == id }) else {
            throw .user("Show the track before extracting sound from its clip.")
        }
        return item
    }

    func picture(_ id: String, in project: Project) throws(PipelineError) -> PictureClip {
        let cuts = TimelineBuilder.effectiveCuts(project)
        guard let cut = cuts.first(where: { $0.id == id }), let source = project.sources.first(where: { $0.id == cut.source }),
              let entry = TimelineMap(cuts: cuts).entries.first(where: { $0.cutID == id }) else { throw .user("Clip no longer available.") }
        return PictureClip(cut: cut, source: source, outputStart: entry.outputStart)
    }

    /// The recordings heard under a clip whose camera sound is not. Empty when the camera is what is heard.
    func linkedSound(of clip: PictureClip, project: Project) async throws(PipelineError) -> [LinkedSound] {
        guard let mix = project.audioMix, mix.camera.muted || clip.cut.includeAudio == false else { return [] }
        var found: [LinkedSound] = []
        for track in mix.tracks where track.referenceSource == clip.source.id && !track.level.muted {
            let usable = Self.usable(track, end: try await soundEnd(try mediaFile(track.asset)))
            guard usable.upperBound + track.offset > clip.cut.in, usable.lowerBound + track.offset < clip.cut.out else { continue }
            found.append(LinkedSound(track: track, usable: usable))
        }
        return found
    }

    /// First media second an overlay shows, everything it shows, and the part it repeats when it is longer than its video.
    static func visible(_ item: RenderTimeline.Cutaway, pictureEnd: Double?)
        -> (first: Double, whole: ClosedRange<Double>, loop: ClosedRange<Double>?) {
        let base = max(0, item.assetIn), offset = max(0, item.mediaOffset)
        guard item.isManual, let end = pictureEnd, end > base + 0.001, base + offset + item.duration > end + 1e-3 else {
            return (base + offset, (base + offset)...(base + offset + item.duration), nil)
        }
        let first = base + offset.truncatingRemainder(dividingBy: end - base)
        guard first + item.duration > end + 1e-3 else { return (first, first...(first + item.duration), nil) }
        return (first, base...end, base...end)
    }

    /// The taken part in media seconds and its output time. What would land before the timeline starts is left out.
    private static func placed(_ options: AudioExtractionOptions, visible: ClosedRange<Double>,
                               outputStart: Double) throws(PipelineError) -> (ClosedRange<Double>, Double) {
        let range = options.range ?? visible
        if let at = options.at { return (range, at) }
        let at = outputStart + range.lowerBound - visible.lowerBound
        guard at < 0 else { return (range, at) }
        guard range.lowerBound - at < range.upperBound else { throw .user("That part would land before the timeline starts.") }
        return ((range.lowerBound - at)...range.upperBound, 0)
    }

    /// No range, or one that covers the clip's visible part to within a frame or so.
    private static func takesAll(_ options: AudioExtractionOptions, of visible: ClosedRange<Double>) -> Bool {
        options.range.map { $0.lowerBound <= visible.lowerBound + 0.04 && $0.upperBound >= visible.upperBound - 0.04 } ?? true
    }

    private static func part(_ file: URL, _ range: ClosedRange<Double>, end: Double, at: Double = 0) -> [SoundPart] {
        let length = min(range.upperBound, end) - range.lowerBound
        return length > 0 ? [SoundPart(file: file, start: range.lowerBound, duration: length, at: at)] : []
    }

    // MARK: - Tracks

    static func usable(_ track: ProjectAudioTrack, end: Double) -> ClosedRange<Double> {
        let low = max(0, track.trimIn ?? 0)
        return low...max(low, min(end, track.trimOut ?? end))
    }

    /// The track without `range` (its clip's seconds): up to two pieces around it, playing exactly where they did.
    private static func removing(_ range: ClosedRange<Double>, from track: ProjectAudioTrack,
                                 usable: ClosedRange<Double>) -> [ProjectAudioTrack] {
        let low = range.lowerBound - track.offset, high = range.upperBound - track.offset
        var pieces: [ProjectAudioTrack] = []
        if low > usable.lowerBound + 0.001 {
            var left = track
            left.trimOut = low
            left.fades?.fadeOut = 0
            pieces.append(left)
        }
        if high < usable.upperBound - 0.001 {
            var right = copy(track, id: pieces.isEmpty ? track.id : UUID(), asset: track.asset)
            right.trimIn = high
            right.fades?.fadeIn = 0
            pieces.append(right)
        }
        return pieces
    }

    private static func copy(_ track: ProjectAudioTrack, id: UUID, asset: String) -> ProjectAudioTrack {
        var copy = ProjectAudioTrack(id: id, name: track.name, asset: asset, referenceSource: track.referenceSource, offset: track.offset)
        copy.platforms = track.platforms
        copy.licensedPlatforms = track.licensedPlatforms
        copy.attribution = track.attribution
        copy.sourceDuration = track.sourceDuration
        copy.fades = track.fades
        copy.trimIn = track.trimIn
        copy.trimOut = track.trimOut
        copy.lane = track.lane
        copy.level = track.level
        return copy
    }

    /// Platforms every recording may go to. Nil = no limit.
    private static func shared(_ lists: [[String]?]) -> [String]? {
        let limits = lists.compactMap { $0 }
        guard let first = limits.first else { return nil }
        return first.filter { name in limits.allSatisfy { $0.contains(name) } }
    }

    // MARK: - Files

    private static func soundName(_ path: String) -> String {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent + " sound"
    }

    /// A file in the project folder. Links may lead out of it only for footage the user imported that way.
    func mediaFile(_ path: String) throws(PipelineError) -> URL {
        let file = directory.appendingPathComponent(path).standardizedFileURL
        guard !path.isEmpty, !path.hasPrefix("/"), file.path.hasPrefix(directory.standardizedFileURL.path + "/"),
              snapshot.project.sources.contains(where: { $0.path == path }) || !RenderInputs.isOutside(asset: path, projectDir: directory) else {
            throw .user("Choose a file inside the project folder.")
        }
        guard FileManager.default.fileExists(atPath: file.path) else { throw .user("File not found: \(path)") }
        return file
    }

    private func soundEnd(_ file: URL) async throws(PipelineError) -> Double {
        do { return try await SoundExtractor.duration(of: file) } catch { throw Self.soundError(error) }
    }

    static func soundError(_ error: MediaError) -> PipelineError {
        guard case .noTracks(let path) = error else { return .media(error) }
        return .user("There is no sound in \(URL(fileURLWithPath: path).lastPathComponent).")
    }
}
