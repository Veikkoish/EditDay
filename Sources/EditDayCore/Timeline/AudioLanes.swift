import Foundation

/// Which audio row (A2, A3, …) each recording is drawn on. Rows only organise the timeline; they never change the
/// sound. Clips of one recording share a row, and so do sound effects, unless the user moved them, and a row never hides one clip behind another.
public enum AudioLanes {
    /// Where a track is heard, in output time. A linked track is heard under every cut of its source.
    public static func spans(_ track: ProjectAudioTrack, map: TimelineMap) -> [ClosedRange<Double>] {
        let low = track.offset + (track.trimIn ?? 0)
        let high = track.offset + min(track.sourceDuration ?? .infinity, track.trimOut ?? .infinity)
        guard let source = track.referenceSource else { return high > max(0, low) ? [max(0, low)...high] : [] }
        return map.entries.compactMap { entry in
            let from = max(low, entry.sourceIn), to = min(high, entry.sourceOut)
            guard entry.sourceId == source, !entry.isFrozen, from < to else { return nil }
            return entry.output(atSource: from)...entry.output(atSource: to)
        }
    }

    /// Track ids per row, top to bottom. Empty rows do not exist.
    public static func rows(_ tracks: [ProjectAudioTrack], map: TimelineMap) -> [[UUID]] {
        resolve(tracks, map: map).filter { !$0.isEmpty }.map { $0.map(\.id) }
    }

    private static func resolve(_ tracks: [ProjectAudioTrack], map: TimelineMap) -> [[ProjectAudioTrack]] {
        var rows: [[ProjectAudioTrack]] = []
        func fits(_ track: ProjectAudioTrack, _ row: Int) -> Bool {
            let mine = spans(track, map: map)
            return !rows[row].contains { other in
                spans(other, map: map).contains { a in
                    mine.contains { $0.lowerBound < a.upperBound - 1e-6 && a.lowerBound < $0.upperBound - 1e-6 }
                }
            }
        }
        var waiting: [ProjectAudioTrack] = []
        for track in tracks {
            guard let lane = track.lane, (0..<max(tracks.count, 1) * 2).contains(lane) else { waiting.append(track); continue }
            while rows.count <= lane { rows.append([]) }
            if fits(track, lane) { rows[lane].append(track) } else { waiting.append(track) }
        }
        for track in waiting {
            if let row = rows.indices.first(where: { row in rows[row].contains { $0.asset == track.asset || ($0.effect != nil && track.effect != nil) } && fits(track, row) }) {
                rows[row].append(track)
            } else { rows.append([track]) }
        }
        return rows
    }

    /// Replaces a track with `edited` on row `row` (the row count = a new row). If something already plays there at
    /// that time, it lands on its own row instead. Every track's row is written, so the others stay where they are.
    public static func place(_ edited: ProjectAudioTrack, row: Int, in tracks: [ProjectAudioTrack],
                             map: TimelineMap) -> [ProjectAudioTrack] {
        let current = rows(tracks, map: map)
        var others = tracks.filter { $0.id != edited.id }
        for i in others.indices { others[i].lane = current.firstIndex { $0.contains(others[i].id) } }
        var moved = edited
        moved.lane = max(0, min(row, current.count))
        let settled = rows(others + [moved], map: map)
        return tracks.map { track in
            var next = track.id == edited.id ? moved : track
            next.lane = settled.firstIndex { $0.contains(track.id) }
            return next
        }
    }
}
