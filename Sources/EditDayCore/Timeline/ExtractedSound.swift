import Foundation

/// Which footage an extracted sound came from.
public struct SoundOrigin: Codable, Equatable, Sendable {
    public var source: String
    /// Source time of recording time 0.
    public var start: Double
    public init(source: String, start: Double) { self.source = source; self.start = start }
}

/// Keeps sound extracted from a camera clip in step with that clip when words are cut or restored: a cut takes the words
/// out of the sound too, and restoring them joins it again. Sound the user moved off its clip is free and left alone. Pure.
public enum ExtractedSound {
    private static let tolerance = 0.005

    private struct Piece {
        var range: ClosedRange<Double>
        var settings: ProjectAudioTrack
        /// The tracks it is made of with what they played, in source order.
        var made: [(track: ProjectAudioTrack, range: ClosedRange<Double>)]
    }

    /// Whether any clip plays its sound from an extracted track.
    public static func isUsed(in project: Project) -> Bool {
        let map = TimelineMap(cuts: TimelineBuilder.effectiveCuts(project))
        return (project.audioMix?.tracks ?? []).contains { range(of: $0, on: map) != nil }
    }

    /// `project` already has its new cuts and every time-based item moved.
    static func follow(_ project: inout Project, from before: Project) {
        guard var mix = project.audioMix, let tracks = before.audioMix?.tracks, tracks.contains(where: { $0.origin != nil }) else { return }
        let oldCuts = TimelineBuilder.effectiveCuts(before), old = TimelineMap(cuts: oldCuts)
        rejoinAtEdges(&project, tracks: tracks, old: old, cuts: oldCuts)
        let new = TimelineMap(cuts: project.cuts)
        var seen: [(asset: String, origin: SoundOrigin)] = []
        for track in tracks {
            guard let origin = track.origin, !seen.contains(where: { $0.asset == track.asset && $0.origin == origin }) else { continue }
            seen.append((track.asset, origin))
            let mine = tracks.filter { $0.asset == track.asset && $0.origin == origin && range(of: $0, on: old) != nil }
            let kept = Set(mix.tracks.map(\.id))
            guard !mine.isEmpty, mine.allSatisfy({ kept.contains($0.id) }),
                  let first = mix.tracks.firstIndex(where: { $0.id == mine[0].id }) else { continue }
            let here = new.entries.filter { !$0.isFrozen && $0.sourceId == origin.source }.sorted { $0.sourceIn < $1.sourceIn }
            var pieces = mine.compactMap { one in range(of: one, on: old).map { Piece(range: $0, settings: one, made: [(one, $0)]) } }
                .sorted { $0.range.lowerBound < $1.range.lowerBound }
            restore(into: &pieces, added: added(origin.source, old: old, new: new), origin: origin)
            // Footage used twice, or at another speed, has no single place for the sound.
            guard zip(here, here.dropFirst()).allSatisfy({ $0.sourceOut <= $1.sourceIn + tolerance }),
                  !here.contains(where: { entry in !entry.pace.isNormal && pieces.contains { overlap($0.range, entry) != nil } }) else { continue }
            let result = pieces.flatMap { placed($0, on: here, origin: origin) }
            let gone = Set(mine.map(\.id))
            let index = mix.tracks[..<first].filter { !gone.contains($0.id) }.count
            mix.tracks.removeAll { gone.contains($0.id) }
            mix.tracks.insert(contentsOf: result, at: index)
        }
        project.audioMix = mix
    }

    /// Whether a track is sound taken out of a clip, still in its place.
    static func sits(_ track: ProjectAudioTrack, on map: TimelineMap) -> Bool { range(of: track, on: map) != nil }

    /// Restoring words joins them to the clip beside them, also across the edge of a clip whose sound is on a track. There the
    /// words past the edge would be silent, or the ones before it heard twice: each part goes back to the clip it belongs to.
    private static func rejoinAtEdges(_ project: inout Project, tracks: [ProjectAudioTrack], old: TimelineMap, cuts before: [Cut]) {
        for source in Set(tracks.compactMap(\.origin?.source)) {
            let back = added(source, old: old, new: TimelineMap(cuts: project.cuts))
            guard !back.isEmpty else { continue }
            let sounds = tracks.compactMap { track -> ClosedRange<Double>? in
                guard let origin = track.origin, origin.source == source, let length = track.sourceDuration, length > 0,
                      range(of: track, on: old) != nil else { return nil }
                return origin.start...(origin.start + length)
            }.filter { sound in
                // Only where the camera was silenced for it.
                before.contains { $0.freeze == nil && $0.source == source && $0.includeAudio == false && $0.in < sound.upperBound && $0.out > sound.lowerBound }
            }
            let edges = Set(sounds.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
            guard !edges.isEmpty else { continue }
            for range in back {
                let points = [range.lowerBound] + edges.filter { $0 > range.lowerBound && $0 < range.upperBound } + [range.upperBound]
                for (low, high) in zip(points, points.dropFirst()) where high - low > CutEditor.sliver {
                    let middle = (low + high) / 2
                    setSound(low...high, source: source, muted: sounds.contains { $0.contains(middle) }, cuts: &project.cuts)
                }
            }
        }
    }

    /// Gives one end of a clip to the neighbour that is heard (or muted) as it should be, or makes it a clip of its own.
    private static func setSound(_ part: ClosedRange<Double>, source: String, muted: Bool, cuts: inout [Cut]) {
        guard let i = cuts.firstIndex(where: {
            $0.freeze == nil && $0.source == source && $0.in <= part.lowerBound + 1e-6 && $0.out >= part.upperBound - 1e-6
        }), (cuts[i].includeAudio == false) != muted else { return }
        let cut = cuts[i], starts = part.lowerBound - cut.in <= CutEditor.sliver, ends = cut.out - part.upperBound <= CutEditor.sliver
        // A clip of its own is as the user left it.
        guard starts != ends else { return }
        var piece = cut, ids = Set(cuts.map(\.id))
        piece.includeAudio = muted ? false : nil
        piece.id = CutEditor.freshId(&ids)
        if ends {
            cuts[i] = cut.piece(last: false)
            cuts[i].out = part.lowerBound
            piece = piece.piece(first: false)
            piece.in = part.lowerBound
            piece.outputStart = cut.outputStart.map { $0 + cut.pace.length(from: cut.in, to: part.lowerBound) }
            if i + 1 < cuts.count, cuts[i + 1].source == source, abs(cuts[i + 1].in - cut.out) < tolerance, piece.continues(into: cuts[i + 1]) {
                cuts[i + 1].in = piece.in
                cuts[i + 1].outputStart = piece.outputStart
            } else { cuts.insert(piece, at: i + 1) }
        } else {
            cuts[i].in = part.upperBound
            cuts[i].outputStart = cut.outputStart.map { $0 + cut.pace.length(from: cut.in, to: part.upperBound) }
            cuts[i].fades = cut.fades?.halves.right
            piece = piece.piece(last: false)
            piece.out = part.upperBound
            if i > 0, cuts[i - 1].source == source, abs(cuts[i - 1].out - cut.in) < tolerance, cuts[i - 1].continues(into: piece) {
                cuts[i - 1].out = piece.out
            } else {
                cuts[i].transition = nil
                cuts.insert(piece, at: i)
            }
        }
    }

    /// The source range a track plays while it still sits exactly on its footage.
    private static func range(of track: ProjectAudioTrack, on map: TimelineMap) -> ClosedRange<Double>? {
        guard track.referenceSource == nil, let origin = track.origin, let length = track.sourceDuration else { return nil }
        let low = origin.start + (track.trimIn ?? 0), high = origin.start + min(length, track.trimOut ?? length)
        guard low.isFinite, high.isFinite, high > low else { return nil }
        let sits = map.entries.contains { entry in
            !entry.isFrozen && entry.sourceId == origin.source && entry.pace.isNormal && low >= entry.sourceIn - tolerance && high <= entry.sourceOut + 0.05
                && abs(entry.outputStart - entry.sourceIn - (track.offset - origin.start)) < tolerance
        }
        return sits ? low...high : nil
    }

    /// Source ranges on the timeline now that were not there before.
    private static func added(_ source: String, old: TimelineMap, new: TimelineMap) -> [ClosedRange<Double>] {
        let had = old.keptRanges(for: source).sorted { $0.lowerBound < $1.lowerBound }
        return new.keptRanges(for: source).flatMap { range -> [ClosedRange<Double>] in
            var out: [ClosedRange<Double>] = [], cursor = range.lowerBound
            for kept in had where kept.upperBound > cursor && kept.lowerBound < range.upperBound {
                if kept.lowerBound > cursor + 1e-6 { out.append(cursor...kept.lowerBound) }
                cursor = max(cursor, kept.upperBound)
            }
            if range.upperBound > cursor + 1e-6 { out.append(cursor...range.upperBound) }
            return out
        }.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Footage that came back beside a piece brings its sound back, and joins the pieces on both sides.
    private static func restore(into pieces: inout [Piece], added: [ClosedRange<Double>], origin: SoundOrigin) {
        guard let length = pieces.first?.settings.sourceDuration else { return }
        for back in added {
            let low = max(back.lowerBound, origin.start), high = min(back.upperBound, origin.start + length)
            guard high - low > 1e-6 else { continue }
            let left = pieces.firstIndex { abs($0.range.upperBound - low) < tolerance }
            let right = pieces.firstIndex { abs($0.range.lowerBound - high) < tolerance }
            switch (left, right) {
            case (let l?, let r?) where l != r:
                pieces[l].range = pieces[l].range.lowerBound...pieces[r].range.upperBound
                if pieces[l].made.isEmpty { pieces[l].settings = pieces[r].settings }
                pieces[l].made += pieces[r].made
                pieces.remove(at: r)
            case (let l?, _): pieces[l].range = pieces[l].range.lowerBound...high
            case (nil, let r?): pieces[r].range = low...pieces[r].range.upperBound
            case (nil, nil):
                // Back in the middle of a larger cut.
                guard let near = pieces.min(by: { distance($0.range, low) < distance($1.range, low) }) else { continue }
                pieces.append(Piece(range: low...high, settings: near.settings, made: []))
                pieces.sort { $0.range.lowerBound < $1.range.lowerBound }
            }
        }
        // A piece made beside an existing one shares its settings, never its id.
        var used = Set<UUID>()
        for i in pieces.indices.sorted(by: { pieces[$0].made.count > pieces[$1].made.count })
        where !used.insert(pieces[i].settings.id).inserted {
            pieces[i].settings = pieces[i].settings.copy(id: UUID())
        }
    }

    private static func placed(_ piece: Piece, on entries: [TimelineMap.Entry], origin: SoundOrigin) -> [ProjectAudioTrack] {
        var settings = piece.settings
        settings.volumeKeyframes = piece.made.isEmpty ? settings.volumeKeyframes : VolumeCurve.joined(piece.made.map { made in
            (made.track.volumeKeyframes, (made.range.lowerBound - origin.start)...(made.range.upperBound - origin.start))
        })
        guard let length = settings.sourceDuration else { return [] }
        var spans: [(range: ClosedRange<Double>, offset: Double)] = []
        for entry in entries {
            guard let part = overlap(piece.range, entry) else { continue }
            let offset = entry.outputStart - entry.sourceIn + origin.start
            if let last = spans.last, abs(last.offset - offset) < 1e-6, abs(last.range.upperBound - part.lowerBound) < 1e-6 {
                spans[spans.count - 1].range = last.range.lowerBound...part.upperBound
            } else { spans.append((part, offset)) }
        }
        let first = piece.made.first, last = piece.made.last
        return spans.enumerated().map { index, span in
            var track = index == 0 ? settings : settings.copy(id: UUID())
            track.offset = span.offset
            let from = span.range.lowerBound - origin.start, to = span.range.upperBound - origin.start
            track.trimIn = from > 1e-6 ? from : nil
            track.trimOut = to < length - 1e-6 ? to : nil
            // The user's fades stay at the ends they were made for, not at a cut.
            let starts = first.map { abs($0.range.lowerBound - span.range.lowerBound) < tolerance } ?? false
            let ends = last.map { abs($0.range.upperBound - span.range.upperBound) < tolerance } ?? false
            let fades = ClipFades(fadeIn: starts ? first?.track.fades?.fadeIn ?? 0 : 0, fadeOut: ends ? last?.track.fades?.fadeOut ?? 0 : 0)
            track.fades = fades.fadeIn > 0 || fades.fadeOut > 0 ? fades : nil
            return track
        }
    }

    private static func overlap(_ range: ClosedRange<Double>, _ entry: TimelineMap.Entry) -> ClosedRange<Double>? {
        let low = max(range.lowerBound, entry.sourceIn), high = min(range.upperBound, entry.sourceOut)
        return high - low > CutEditor.sliver ? low...high : nil
    }

    private static func distance(_ range: ClosedRange<Double>, _ time: Double) -> Double {
        max(range.lowerBound - time, time - range.upperBound, 0)
    }
}
