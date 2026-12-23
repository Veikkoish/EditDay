import EditDayCore
import Foundation

extension RegionTracker {
    /// Following one outline in one direction: the thing itself, and the whole scene. A thing that stands still in the
    /// scene stays where the scene says while a hand covers it.
    struct Run: Sendable {
        struct Step: Sendable {
            /// From the outline as it was pointed out to this frame.
            var map: AffineMap
            var seen: Bool
            var confidence: Double
        }

        private let corners: [PicturePoint]
        private var thing: Follower
        private var scene: Follower
        /// The thing has moved with the scene in every frame it was certain in.
        private var standsStill = true
        /// Where the thing and the scene were when the thing was last found.
        private var found = (thing: AffineMap.identity, scene: AffineMap.identity)
        private var missed = 0
        let widened: Bool

        var canFollow: Bool { thing.points.count >= 4 }

        init(start: GrayFrame, corners: [PicturePoint]) {
            self.corners = corners
            let own = Self.choose(in: start, corners: corners)
            widened = own.widened
            thing = Follower(start: start, points: own.points, renewsWhenFew: false) { frame, map in
                Self.choose(in: frame, corners: corners.map(map.apply)).points
            }
            let all: @Sendable (GrayFrame) -> [PicturePoint] = { frame in
                CornerPoints.find(in: frame.levels[0], count: 100, spacing: max(8, frame.height / 22)) { _, _ in true }
            }
            scene = Follower(start: start, points: all(start), renewsWhenFew: true) { frame, _ in all(frame) }
        }

        mutating func step(to frame: GrayFrame) -> Step {
            let around = scene.step(to: frame)
            // Where it would be if it stood still in the scene since it was last found.
            let predicted = around.flatMap { now in found.scene.inverse.map { found.thing.then($0.then(now.map)) } }
            let limit = 0.02 * Double(max(frame.width, frame.height)), still = standsStill, corners = corners
            let own = thing.step(to: frame, expected: predicted.map { [$0] } ?? []) { fit in
                // Few points that contradict the scene are on whatever is passing in front.
                guard still, let predicted, fit.confidence < 0.45 else { return true }
                return Self.distance(fit.map, predicted, of: corners) < limit
            }
            if let own {
                if let predicted, own.confidence > 0.5, Self.distance(own.map, predicted, of: corners) > limit { standsStill = false }
                missed = 0
                // Without the scene the next prediction starts from the last frame that had both.
                if let around { found = (own.map, around.map) }
                return Step(map: own.map, seen: isInPicture(own.map, frame), confidence: own.confidence)
            }
            missed += 1
            if standsStill, let predicted, around?.confidence ?? 0 > 0.25 {
                return Step(map: predicted, seen: isInPicture(predicted, frame), confidence: 0)
            }
            return Step(map: predicted ?? thing.map, seen: missed <= 2, confidence: 0)
        }

        private static func distance(_ a: AffineMap, _ b: AffineMap, of corners: [PicturePoint]) -> Double {
            corners.map { let p = a.apply($0), q = b.apply($0); return hypot(p.x - q.x, p.y - q.y) }.max() ?? 0
        }

        /// Some of the outline is still on screen.
        private func isInPicture(_ map: AffineMap, _ frame: GrayFrame) -> Bool {
            let box = NormalizedRect.around(corners.map(map.apply)), w = Double(frame.width), h = Double(frame.height)
            let across = min(box.maxX, w) - max(box.x, 0), down = min(box.maxY, h) - max(box.y, 0)
            return across > 0 && down > 0 && across * down > 0.06 * box.width * box.height
        }

        // MARK: - Points

        /// Points on the thing and its edge; when it is too plain (a trackpad), also on what is around it.
        private static func choose(in frame: GrayFrame, corners: [PicturePoint]) -> (points: [PicturePoint], widened: Bool) {
            var best: [PicturePoint] = []
            for (n, factor) in [1.12, 1.6, 2.4, 4].enumerated() {
                let area = grown(corners, by: factor), box = NormalizedRect.around(area)
                let spacing = max(4, Int((max(1, box.width * box.height) / Double(RegionTracker.points)).squareRoot() * 0.6))
                best = CornerPoints.find(in: frame.levels[0], count: RegionTracker.points, spacing: spacing) { x, y in
                    x >= box.x && x <= box.maxX && y >= box.y && y <= box.maxY && contains(area, x, y)
                }
                // Spread over the thing, not all in one corner of it.
                if best.count >= 24, isSpread(best, over: area) { return (best, n > 0) }
            }
            return (best, true)
        }

        private static func isSpread(_ points: [PicturePoint], over area: [PicturePoint]) -> Bool {
            let box = NormalizedRect.around(area), x = box.x + box.width / 2, y = box.y + box.height / 2
            return Set(points.map { ($0.x > x ? 1 : 0) + ($0.y > y ? 2 : 0) }).count >= 3
        }

        private static func grown(_ corners: [PicturePoint], by factor: Double) -> [PicturePoint] {
            let box = NormalizedRect.around(corners), x = box.x + box.width / 2, y = box.y + box.height / 2
            // At least a patch wider, or a small thing would have no edge to look at.
            let sx = max(factor, 1 + 16 / max(1, box.width)), sy = max(factor, 1 + 16 / max(1, box.height))
            return corners.map { PicturePoint(x: x + ($0.x - x) * sx, y: y + ($0.y - y) * sy) }
        }

        private static func contains(_ polygon: [PicturePoint], _ x: Double, _ y: Double) -> Bool {
            var inside = false, j = polygon.count - 1
            for i in polygon.indices {
                let a = polygon[i], b = polygon[j]
                if (a.y > y) != (b.y > y), x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                j = i
            }
            return inside
        }
    }
}
