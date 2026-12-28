import Foundation

/// A picture that stands still for a while: one moment of a recording as a clip of its own on V1, without sound or words.
///
/// The clip's `in…out` only say how long, on a clock that zoom keys and marks run on by, so a still can be pushed in on and
/// drawn on. They lie in the recording where they can: an app that does not know `freeze` then plays that part, as long and as silent.
public enum FreezeFrame {
    public static let defaultSeconds = 2.0
    /// Seconds.
    public static let range = 0.1...120.0

    public enum Place: Equatable, Sendable {
        /// The picture shown at this output time, there. The clip is divided.
        case at(Double)
        /// The last picture of a clip, after it.
        case end(of: String)
    }

    /// Puts a still on V1; everything later moves along, as for footage that is inserted. Returns the id of the new clip.
    @discardableResult
    public static func insert(_ place: Place, seconds: Double, into project: inout Project) throws -> String {
        guard range.contains(seconds) else { throw PrecisionPicture.Failure("A freeze frame lasts \(number(range.lowerBound))–\(number(range.upperBound)) seconds.") }
        let grid = FrameGrid(fps: project.format.fps), frame = grid.seconds(1)
        let length = max(frame, grid.seconds(grid.frame(at: seconds)))
        var cuts = TimelineBuilder.effectiveCuts(project)
        let map = TimelineMap(cuts: cuts)
        guard map.entries.count == cuts.count else { throw PrecisionPicture.Failure("Repair invalid picture ranges before inserting a freeze frame.") }

        // Which clip, which picture of it (output time), and where the still begins.
        let i: Int, shown: Double, at: Double
        switch place {
        case .at(let time):
            let now = grid.seconds(grid.frame(at: time))
            guard time.isFinite, let found = map.entries.lastIndex(where: { $0.outputStart <= now + 1e-9 && now < $0.outputEnd - 1e-9 }) else {
                throw PrecisionPicture.Failure("Move the playhead onto a clip on V1 first.")
            }
            (i, shown) = (found, max(now, map.entries[found].outputStart))
            // A piece shorter than a frame would never be seen.
            at = shown - map.entries[found].outputStart < frame - 1e-9 ? map.entries[found].outputStart : shown
        case .end(let id):
            guard let found = cuts.firstIndex(where: { $0.id == id }) else { throw PrecisionPicture.Failure("Clip no longer available.") }
            let entry = map.entries[found]
            i = found
            // The last frame of the video that shows the clip, never what comes after its cut.
            shown = max(entry.outputStart, grid.seconds(Int((entry.outputEnd * grid.fps - 1e-6).rounded(.up)) - 1))
            at = entry.outputEnd
        }
        let entry = map.entries[i]
        guard !entry.isFrozen else { throw PrecisionPicture.Failure("This picture stands still already. Drag its edge to make it longer.") }
        guard let recording = project.sources.first(where: { $0.id == entry.sourceId })?.duration else {
            throw PrecisionPicture.Failure("Picture no longer available.")
        }

        let before = project, clip = cuts[i]
        var ids = Set(cuts.map(\.id))
        let starts = at <= entry.outputStart + 1e-9, ends = at >= entry.outputEnd - 1e-9
        var still = clip.piece(first: starts, last: ends)
        still.id = CutEditor.freshId(&ids)
        still.standStill(at: entry.source(atOutput: shown), seconds: length, recording: recording)
        still.outputStart = clip.outputStart == nil ? nil : at
        if starts {
            cuts[i] = clip.piece(first: false)
            cuts.insert(still, at: i)
        } else if ends {
            cuts[i] = clip.piece(last: false)
            cuts.insert(still, at: i + 1)
        } else {
            var right = clip.piece(first: false)
            right.id = CutEditor.freshId(&ids)
            right.in = entry.cutTime(atOutput: at)
            right.outputStart = clip.outputStart == nil ? nil : at
            cuts[i] = clip.piece(last: false)
            cuts[i].out = right.in
            cuts.insert(contentsOf: [still, right], at: i + 1)
        }
        // Clips with a place of their own move; the others follow by themselves.
        if cuts.contains(where: { $0.outputStart != nil }) {
            let index = cuts.firstIndex { $0.id == still.id } ?? i
            let places = Dictionary(map.entries.map { ($0.cutID, $0.outputStart) }, uniquingKeysWith: { a, _ in a })
            for n in cuts.indices {
                let old = places[cuts[n].id] ?? at
                cuts[n].outputStart = n > index ? max(old, at) + length : n == index ? at : old
            }
        }
        PrecisionPicture.ripple(&project, at..<at, length)
        // The still has the layout its picture had.
        if let sections = before.compositionSections, var now = project.compositionSections, now.count == sections.count,
           let k = sections.firstIndex(where: { Double($0.startMs) <= shown * 1000 + 0.5 && shown * 1000 + 0.5 < Double($0.endMs) }) {
            let from = Int((at * 1000).rounded()), to = Int(((at + length) * 1000).rounded())
            (now[k].startMs, now[k].endMs) = (min(now[k].startMs, from), max(now[k].endMs, to))
            project.compositionSections = now
        }
        project.cuts = cuts
        ExtractedSound.follow(&project, from: before)
        return still.id
    }

    /// Sets how long stills last; what comes later moves along. Returns how many changed.
    public static func setLength(_ seconds: Double, ids: Set<String>, project: inout Project) throws -> Int {
        guard range.contains(seconds) else { throw PrecisionPicture.Failure("A freeze frame lasts \(number(range.lowerBound))–\(number(range.upperBound)) seconds.") }
        let grid = FrameGrid(fps: project.format.fps)
        var changed = 0
        // From the right, so that earlier times still mean the same.
        for entry in TimelineMap(cuts: TimelineBuilder.effectiveCuts(project)).entries.reversed() where entry.isFrozen && ids.contains(entry.cutID) {
            let end = grid.frame(at: entry.outputStart + seconds)
            guard abs(grid.seconds(end) - entry.outputEnd) > 1e-6 else { continue }
            _ = try PrecisionPicture.apply(.trim(.picture(entry.cutID), .end, end), project: &project, ripple: .everything)
            changed += 1
        }
        return changed
    }

    /// Removes every still and closes the gaps, for an edit that makes a new list of cuts.
    static func takeOut(of project: inout Project) -> [Cut] {
        let cuts = TimelineBuilder.effectiveCuts(project), stills = cuts.filter { $0.freeze != nil }
        guard !stills.isEmpty else { return [] }
        let map = TimelineMap(cuts: cuts)
        project.cuts = cuts.filter { $0.freeze == nil }
        PrecisionPicture.placeAfterRemoval(&project.cuts, original: map, removed: Set(stills.map(\.id)))
        for entry in map.entries.reversed() where entry.isFrozen { PrecisionPicture.ripple(&project, entry.outputStart..<entry.outputEnd) }
        return stills
    }

    /// Puts them where their moment plays now. One whose moment is gone is gone too.
    static func putBack(_ stills: [Cut], into project: inout Project) {
        for still in stills {
            let map = TimelineMap(cuts: project.cuts)
            guard let moment = still.freeze, let entry = map.entryIndex(forSource: still.source, time: moment).map({ map.entries[$0] }) else { continue }
            let at = entry.output(atSource: moment), last = entry.outputEnd - at < 1.5 / project.format.fps
            guard let id = try? insert(last ? .end(of: entry.cutID) : .at(at), seconds: max(range.lowerBound, still.out - still.in), into: &project),
                  let i = project.cuts.firstIndex(where: { $0.id == id }) else { continue }
            var whole = still
            (whole.id, whole.outputStart, whole.transition) = (id, project.cuts[i].outputStart, project.cuts[i].transition)
            whole.out = max(whole.out, whole.in + range.lowerBound)
            project.cuts[i] = whole
        }
    }

    private static func number(_ value: Double) -> String { value == value.rounded() ? "\(Int(value))" : "\(value)" }
}

extension Cut {
    /// Turns this copy of a clip into a still of its look at `moment` (source seconds).
    mutating func standStill(at moment: Double, seconds: Double, recording: Double) {
        // Zoomed as much as it is then, and marks as far drawn as they are then.
        let scale = zoomKeyframes.map { ZoomKeyframe.scale(at: moment, keys: ZoomKeyframe.ordered($0)) }
        // Where it fits, the range is the recording from that moment on.
        `in` = max(0, min(moment, recording - seconds))
        out = `in` + seconds
        zoomKeyframes = scale.flatMap { $0 == 1 ? nil : [ZoomKeyframe(sourceTime: `in`, scale: $0)] }
        highlights = highlights?.compactMap { $0.frozen(at: moment, clock: `in`) }
        if highlights?.isEmpty == true { highlights = nil }
        (freeze, speed, ramp, includeAudio) = (moment, nil, nil, false)
    }

    /// A still that was made longer at its start can count from before the recording; its clock is set right then.
    mutating func settleStill() {
        guard freeze != nil, `in` < 0 else { return }
        let shift = -`in`
        `in` = 0
        out += shift
        zoomKeyframes = zoomKeyframes?.map { var key = $0; key.sourceTime += shift; return key }
        highlights = highlights?.compactMap { mark in
            // One that was there all along is there from the new start too.
            guard var next = mark.moved(by: shift) else { return nil }
            if mark.start == 0, mark.draw == 0 { next.start = 0 }
            return next
        }
    }
}

extension PictureHighlight {
    /// The mark as it is at `moment`, for a picture that stands still from then on and counts from `clock`. Nil when it does not show.
    func frozen(at moment: Double, clock: Double) -> Self? {
        guard state(at: moment) != nil else { return nil }
        var mark = self
        mark.end = nil
        // It goes on being drawn if it was, and is there from the start if it was done.
        mark.start = clock - (moment - start)
        if moment - start >= draw { (mark.start, mark.draw) = (0, 0) } else if mark.start < 0 { (mark.start, mark.draw) = (clock, draw - (moment - start)) }
        if let path {
            // A path is known between its keys only, so they lie wide enough apart for any still.
            let map = path.map(at: moment), far = 10 * FreezeFrame.range.upperBound
            mark.path = MarkPath(seeds: path.seeds.map { var seed = $0; seed.time = clock; return seed },
                                 keys: [.init(time: clock - far, map: map), .init(time: clock + far, map: map)])
        }
        return mark
    }
}

extension TimelineMap.Entry {
    /// Output seconds it could begin earlier; a still has no end to its footage.
    var roomBefore: Double { isFrozen ? FreezeFrame.range.upperBound : pace.length(from: 0, to: sourceIn) }
    func roomAfter(_ recording: Double) -> Double { isFrozen ? FreezeFrame.range.upperBound : pace.length(from: sourceOut, to: recording) }
}
