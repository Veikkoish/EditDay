import Foundation

/// Half-open edited output range. Placement is normalized to the output canvas.
public struct CompositionSection: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case video, cutout, hidden }
    public var startMs: Int
    public var endMs: Int
    public var mode: Mode
    public var centerX: Double
    public var centerY: Double
    public var scale: Double
    public var colorHex: String
    public var graphicsBehind: Bool

    public init(startMs: Int, endMs: Int, mode: Mode, centerX: Double = 0.5, centerY: Double = 0.5,
                scale: Double = 1, colorHex: String = "#000000", graphicsBehind: Bool = false) {
        self.startMs = startMs
        self.endMs = endMs
        self.mode = mode
        self.centerX = centerX
        self.centerY = centerY
        self.scale = scale
        self.colorHex = colorHex
        self.graphicsBehind = graphicsBehind
    }

    public func isValid(durationMs: Int) -> Bool {
        startMs >= 0 && startMs < endMs && endMs <= durationMs &&
        (0...1).contains(centerX) && (0...1).contains(centerY) && scale.isFinite && scale > 0 &&
        colorHex.first == "#" && colorHex.utf8.count == 7 && colorHex.dropFirst().allSatisfy(\.isHexDigit) &&
        (!graphicsBehind || mode == .cutout)
    }
}

extension RenderTimeline {
    public func compositionSection(atMs time: Int) -> CompositionSection? {
        compositionSections.first { $0.startMs <= time && time < $0.endMs }
    }
}

extension Project {
    /// Carry only material present on both timelines. Restored gaps inherit the project layout.
    public mutating func remapSections(from previous: Project) {
        guard let sections = previous.compositionSections,
              cuts != previous.cuts || timelineCleared != previous.timelineCleared else { return }
        let old = TimelineMap(cuts: TimelineBuilder.effectiveCuts(previous))
        let new = TimelineMap(cuts: TimelineBuilder.effectiveCuts(self))
        // Sound, color or zoom changes move nothing, so the sections stay exactly as they are.
        guard old.entries != new.entries else { return }
        /// How far apart the two clips show the same frame on the timeline.
        func distance(_ a: TimelineMap.Entry, _ b: TimelineMap.Entry) -> Double {
            let t = max(a.sourceIn, b.sourceIn)
            return abs(a.output(atSource: t) - b.output(atSource: t))
        }
        var result: [CompositionSection] = [], last: Int?
        for target in new.entries {
            var pieces: [(from: Int, section: CompositionSection)] = []
            if target.isFrozen, let still = old.entries.first(where: { $0.cutID == target.cutID }) {
                // It shows no footage to go by, only its own time.
                for (index, section) in sections.enumerated() {
                    var piece = section
                    func now(_ ms: Int) -> Int {
                        Int((min(target.outputEnd, max(target.outputStart, Double(ms) / 1000 - still.outputStart + target.outputStart)) * 1000).rounded())
                    }
                    (piece.startMs, piece.endMs) = (now(section.startMs), now(section.endMs))
                    if piece.endMs > piece.startMs { pieces.append((index, piece)) }
                }
            }
            // The same footage can play more than once: the clip itself decides, then the nearest one on the timeline.
            let origins = target.isFrozen ? [] : old.entries.filter {
                !$0.isFrozen && $0.sourceId == target.sourceId && $0.sourceIn < target.sourceOut && target.sourceIn < $0.sourceOut
            }.sorted {
                ($0.cutID != target.cutID ? 1 : 0, distance($0, target)) < ($1.cutID != target.cutID ? 1 : 0, distance($1, target))
            }
            var open = [(target.sourceIn, target.sourceOut)]
            for source in origins {
                var left: [(Double, Double)] = []
                for part in open {
                    let low = max(part.0, source.sourceIn), high = min(part.1, source.sourceOut)
                    guard high > low else { left.append(part); continue }
                    if low > part.0 { left.append((part.0, low)) }
                    if high < part.1 { left.append((high, part.1)) }
                    for (index, section) in sections.enumerated() {
                        let start = max(low, source.source(atOutput: Double(section.startMs) / 1000))
                        let end = min(high, source.source(atOutput: Double(section.endMs) / 1000))
                        guard end > start else { continue }
                        var piece = section
                        piece.startMs = Int((target.output(atSource: start) * 1000).rounded())
                        piece.endMs = Int((target.output(atSource: end) * 1000).rounded())
                        pieces.append((index, piece))
                    }
                }
                open = left
            }
            for (from, var piece) in pieces.sorted(by: { $0.section.startMs < $1.section.startMs }) {
                piece.startMs = max(piece.startMs, result.last?.endMs ?? 0)
                guard piece.endMs > piece.startMs else { continue }
                // One layout over several clips stays one layout.
                if from == last, let end = result.last?.endMs, end == piece.startMs {
                    result[result.count - 1].endMs = piece.endMs
                } else { result.append(piece) }
                last = from
            }
        }
        compositionSections = result.isEmpty ? nil : result
    }
}
