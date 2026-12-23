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
        let old = TimelineMap(cuts: TimelineBuilder.effectiveCuts(before)), new = TimelineMap(cuts: project.cuts)
        var seen: [(asset: String, origin: SoundOrigin)] = []
        for track in tracks {
            guard let origin = track.origin, !seen.contains(where: { $0.asset == track.asset && $0.origin == origin }) else { continue }
            seen.append((track.asset, origin))
            let mine = tracks.filter { $0.asset == track.asset && $0.origin == origin && range(of: $0, on: old) != nil }
            let kept = Set(mix.tracks.map(\.id))
            guard !mine.isEmpty, mine.allSatisfy({ kept.contains($0.id) }),
                  let first = mix.tracks.firstIndex(where: { $0.id == mine[0].id }) else { continue }
            let here = new.entries.filter { $0.sourceId == origin.source }
            var pieces = mine.compactMap { one in range(of: one, on: old).map { Piece(range: $0, settings: one, made: [(one, $0)]) } }
                .sorted { $0.range.lowerBound < $1.range.lowerBound }
            restore(into: &pieces, added: added(origin.source, old: old, new: new), origin: origin)
            // Footage used twice, or at another speed, has no single place for the sound.
            guard zip(here, here.dropFirst()).allSatisfy({ $0.sourceOut <= $1.sourceIn + tolerance }),
                  !here.contains(where: { entry in entry.speed != 1 && pieces.contains { overlap($0.range, entry) != nil } }) else { continue }
            let result = pieces.flatMap { placed($0, on: here, origin: origin) }
            let gone = Set(mine.map(\.id))
            let index = mix.tracks[..<first].filter { !gone.contains($0.id) }.count
            mix.tracks.removeAll { gone.contains($0.id) }
            mix.tracks.insert(contentsOf: result, at: index)
        }
        project.audioMix = mix
    }

    /// The source range a track plays while it still sits exactly on its footage.
    private static func range(of track: ProjectAudioTrack, on map: TimelineMap) -> ClosedRange<Double>? {
        guard track.referenceSource == nil, let origin = track.origin, let length = track.sourceDuration else { return nil }
        let low = origin.start + (track.trimIn ?? 0), high = origin.start + min(length, track.trimOut ?? length)
        guard low.isFinite, high.isFinite, high > low else { return nil }
        let sits = map.entries.contains { entry in
            entry.sourceId == origin.source && entry.speed == 1 && low >= entry.sourceIn - tolerance && high <= entry.sourceOut + 0.05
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
        let settings = piece.settings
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
