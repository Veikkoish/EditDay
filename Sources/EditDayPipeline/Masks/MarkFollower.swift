import EditDayCore
import EditDayMedia
import EditDayVision
import Foundation

/// Follows what a mark points at through the footage of its clip.
struct MarkFollower: Sendable {
    /// Followed on each side of what the clip shows, so that trimming it a little longer keeps the mark.
    static let handle = 1.0
    var tracker: any RegionTracking = RegionTracker()

    struct Result: Sendable {
        var path: MarkPath
        /// For the agent: what to look at. Times are timeline seconds.
        var notes: [String]
    }

    func follow(_ seeds: [MarkSeed], on clip: MarkClip) async throws(PipelineError) -> Result {
        guard clip.still == nil else { throw .user("a freeze frame does not move; its marks need no following") }
        guard !clip.isPhoto else { throw .user("a photo does not move; its marks need no following") }
        guard let url = clip.url else { throw .user("the file of \(clip.id) is missing") }
        try await Self.checkLength(clip, url)
        let seeds = seeds.sorted { $0.time < $1.time }
        let toFile = clip.uncrop
        guard let back = toFile.inverse else { throw .user("\(clip.id) is cropped to nothing") }
        let found = seeds.map { RegionSeed(time: $0.time + clip.fileOffset, corners: $0.corners.map(toFile.apply)) }
        let range = (clip.shown.lowerBound + clip.fileOffset - Self.handle)...(clip.shown.upperBound + clip.fileOffset + Self.handle)
        let track: RegionTrack
        do throws(VisionError) { track = try await tracker.track(url: url, range: range, seeds: found, progress: nil) } catch {
            throw .user("cannot follow it: \(Self.describe(error)). Point at it where it is clear to see, with a little of its edge inside the box")
        }
        let keys = track.samples.map { MarkPath.Key(time: $0.time - clip.fileOffset, map: toFile.then($0.map).then(back), seen: $0.seen) }
        return Result(path: MarkPath(seeds: seeds, keys: keys).thinned(), notes: Self.notes(track, clip))
    }

    /// The marks' clock does not start over with the file, so past its end a mark would be nowhere.
    static func checkLength(_ clip: MarkClip, _ url: URL) async throws(PipelineError) {
        guard clip.startsOver, let end = await BlockingIO.run({ _ in MediaCheck.pictureEnd(url) }),
              clip.shown.upperBound + clip.fileOffset > end + 0.1 else { return }
        throw .user("\(clip.id) lasts longer than its file and starts over; a mark cannot follow that. End the clip by "
            + "\(Format.number(clip.output(end - clip.fileOffset), 1)) s first (eday set \(clip.id) end=…)")
    }

    static func describe(_ error: VisionError) -> String {
        if case .failed(let message) = error { return message }
        return "\(error)"
    }

    private static func notes(_ track: RegionTrack, _ clip: MarkClip) -> [String] {
        let shown = track.samples.filter { clip.shown.contains($0.time - clip.fileOffset) }
        func stretches(_ matches: (RegionTrack.Sample) -> Bool) -> String? {
            var out: [(Double, Double)] = [], open = false
            for s in shown {
                let time = clip.output(s.time - clip.fileOffset)
                if matches(s) {
                    if open { out[out.count - 1].1 = time } else { out.append((time, time)) }
                    open = true
                } else { open = false }
            }
            let long = out.filter { $0.1 - $0.0 > 0.1 }
            guard !long.isEmpty else { return nil }
            return long.prefix(4).map { "\(Format.number($0.0, 1))–\(Format.number($0.1, 1)) s" }.joined(separator: ", ") + (long.count > 4 ? " …" : "")
        }
        var out: [String] = []
        if let gone = stretches({ !$0.seen }) { out.append("lost, so the mark is hidden: \(gone)") }
        if let covered = stretches({ $0.seen && $0.confidence == 0 }) { out.append("covered, placed by the rest of the scene: \(covered)") }
        if track.usedSurroundings { out.append("it has few details of its own, so what lies around it was followed too; look closely") }
        return out
    }
}
