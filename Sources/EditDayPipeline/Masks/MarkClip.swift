import EditDayCore
import Foundation

/// A clip that marks can be drawn on, V1 or a photo or video over it, and its clocks: timeline seconds, the seconds its
/// marks count in, and seconds in its file.
public struct MarkClip: Sendable, Equatable {
    public let target: GradeTarget
    public let url: URL?
    public let isPhoto: Bool
    /// Timeline seconds.
    public let start: Double, end: Double
    /// The marks' clock at `start`, and how fast it runs.
    let clockIn: Double, pace: Pace
    /// File time = marks' clock + this.
    let fileOffset: Double
    /// Marks are placed in this part of the upright frame.
    let crop: NormalizedRect
    /// The second of the file a freeze frame shows all the time.
    var still: Double?
    /// A video placed by hand starts over when it lasts longer than its file.
    var startsOver = false

    public var id: String { target.id }

    static func find(_ id: String, in content: SessionContent) throws(PipelineError) -> MarkClip {
        if id.hasPrefix("V1:") {
            guard let s = content.timeline.segments.first(where: { "V1:" + ($0.cutID ?? "") == id }) else {
                throw .user("No clip \(id) on V1 (see eday timeline)")
            }
            return MarkClip(target: .cut(String(id.dropFirst(3))), url: content.inputs.sources[s.sourceId], isPhoto: false, start: s.outputStart,
                            end: s.outputEnd, clockIn: s.sourceIn, pace: s.pace, fileOffset: 0, crop: .full, still: s.freeze)
        }
        let c = try AgentTime.overlay(id, content)
        guard c.kind == "photo" || c.kind == "video" else { throw .user("\(id) is a graphic, not a picture with marks") }
        return MarkClip(target: .overlay(id), url: content.inputs.cutawayAssets[id], isPhoto: c.kind == "photo", start: c.outputStart,
                        end: c.outputEnd, clockIn: c.mediaOffset, pace: .normal, fileOffset: c.assetIn, crop: c.validCrop ?? .full,
                        startsOver: c.isManual && c.kind == "video")
    }

    /// Timeline seconds to the marks' clock. Up to a frame outside the clip is pulled in; more is an error.
    func local(_ time: Double) throws(PipelineError) -> Double {
        guard time.isFinite, time >= start - 0.04, time <= end + 0.04 else {
            throw .user(String(format: "Time %.2f is outside the clip (%.2f–%.2f)", time, start, end))
        }
        return pace.source(from: clockIn, after: min(max(time, start), end) - start)
    }

    func output(_ local: Double) -> Double { start + pace.length(from: clockIn, to: local) }

    /// The second of the file shown at a moment of the marks' clock.
    func fileTime(_ local: Double) -> Double { still ?? local + fileOffset }

    /// Nothing in it moves, so marks need no following.
    var standsStill: Bool { isPhoto || still != nil }

    /// The marks' clock while the clip shows.
    var shown: ClosedRange<Double> { clockIn...max(clockIn, pace.source(from: clockIn, after: max(0, end - start))) }

    /// From fractions of the cropped picture to fractions of the whole upright frame.
    var uncrop: AffineMap { AffineMap(a: crop.width, d: crop.height, tx: crop.x, ty: crop.y) }

    // MARK: - Marks

    func marks(in project: Project) -> [PictureHighlight] {
        switch target {
        case .video: []
        case .cut(let id): TimelineBuilder.effectiveCuts(project).first { $0.id == id }?.highlights ?? []
        case .overlay(let id): project.cutaways.first { $0.id == id }?.highlights ?? []
        }
    }

    static func set(_ marks: [PictureHighlight], on id: String, in project: inout Project) throws(PipelineError) {
        guard marks.allSatisfy(\.isValid), Set(marks.map(\.id)).count == marks.count else { throw .user("Invalid highlight.") }
        let list = marks.isEmpty ? nil : marks
        guard id.hasPrefix("V1:") else {
            project.cutaways[try ProjectSession.pictureOverlay(id, in: project)].highlights = list
            return
        }
        // Before the first cut the whole recording is one clip that exists only in the timeline.
        var cuts = TimelineBuilder.effectiveCuts(project)
        guard let i = cuts.firstIndex(where: { "V1:" + $0.id == id }) else { throw .user("No clip \(id) on V1") }
        cuts[i].highlights = list
        project.cuts = cuts
    }

    /// The next unused `hN`.
    static func freshID(_ marks: [PictureHighlight]) -> String {
        var n = 1
        while marks.contains(where: { $0.id == "h\(n)" }) { n += 1 }
        return "h\(n)"
    }
}
