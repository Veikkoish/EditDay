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
        guard let sections = previous.compositionSections, cuts != previous.cuts else { return }
        let old = TimelineMap(cuts: TimelineBuilder.effectiveCuts(previous))
        let new = TimelineMap(cuts: TimelineBuilder.effectiveCuts(self))
        // Sound, color or zoom changes move nothing, so the sections stay exactly as they are.
        guard old.entries != new.entries else { return }
        var result: [CompositionSection] = []
        for target in new.entries {
            var pieces: [CompositionSection] = []
            for source in old.entries where source.sourceId == target.sourceId &&
                source.sourceIn < target.sourceOut && target.sourceIn < source.sourceOut {
                for section in sections {
                    let start = max(target.sourceIn, source.sourceIn, source.source(atOutput: Double(section.startMs) / 1000))
                    let end = min(target.sourceOut, source.sourceOut, source.source(atOutput: Double(section.endMs) / 1000))
                    guard end > start else { continue }
                    var piece = section
                    func output(_ t: Double) -> Int { Int((target.output(atSource: t) * 1000).rounded()) }
                    piece.startMs = output(start)
                    piece.endMs = output(end)
                    pieces.append(piece)
                }
            }
            for var piece in pieces.sorted(by: { $0.startMs < $1.startMs }) {
                piece.startMs = max(piece.startMs, result.last?.endMs ?? 0)
                if piece.endMs > piece.startMs { result.append(piece) }
            }
        }
        compositionSections = result.isEmpty ? nil : result
    }
}
