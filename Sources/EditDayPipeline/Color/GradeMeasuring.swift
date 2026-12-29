import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation

/// Looking at clips and working out corrections, for the app's Auto and for `eday grade`.
public enum GradeMeasuring {
    public struct Measured: Sendable {
        public let clip: GradeClip
        /// Small ungraded frames.
        public let frames: [CGImage]
        public let measure: FrameMeasure
    }

    /// Every clip that can be read, in the given order.
    public static func measure(_ clips: [GradeClip], at fractions: [Double] = [0.2, 0.5, 0.8]) async -> [Measured] {
        let shots = clips.map { $0.shots(fractions) }
        let unique = Array(Set(shots.joined()))
        let images = await FrameStats.frames(unique, size: CGSize(width: 180, height: 320))
        var found: [FrameStats.Shot: CGImage] = [:]
        for (shot, image) in zip(unique, images) { found[shot] = image }
        return zip(clips, shots).compactMap { clip, shots in
            let frames = shots.compactMap { found[$0] }
            guard let measure = FrameMeasure.average(frames.compactMap(FrameStats.measure)) else { return nil }
            return Measured(clip: clip, frames: frames, measure: measure)
        }
    }

    /// How a clip measures under grades drawn in order.
    static func graded(_ item: Measured, _ grades: [ColorAdjust?], luts: LUTSet) -> FrameMeasure? {
        FrameMeasure.average(item.frames.compactMap { GradeRenderer.image($0, grades: grades, luts: luts).flatMap(FrameStats.measure) })
    }

    /// Corrections towards `goal`. Clips of one file share a correction, so a jump cut does not change colour, unless
    /// one clearly differs from the rest (the light changed).
    public static func corrections(_ items: [Measured], goal: GradeAuto.Goal = .balanced) -> [GradeTarget: ColorAdjust] {
        var out: [GradeTarget: ColorAdjust] = [:]
        for group in Dictionary(grouping: items, by: { $0.clip.url }).values {
            guard let shared = FrameMeasure.average(group.map(\.measure)) else { continue }
            for item in group {
                let m = item.measure
                let differs = abs(m.mid - shared.mid) > 0.08 || abs(m.warmth - shared.warmth) > 0.25
                out[item.clip.target] = GradeAuto.correct(item.clip.grade, measured: differs ? m : shared, goal: goal)
            }
        }
        return out
    }
}
