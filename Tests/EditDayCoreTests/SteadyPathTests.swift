import Foundation
import Testing
@testable import EditDayCore

@Suite struct SteadyPathTests {
    private let aspect = 16.0 / 9

    /// A camera at (x, y, angle) at each time, as the movement of a picture seen by it.
    private func motion(_ n: Int, fps: Double = 30, run: (Int) -> Int = { _ in 0 }, lost: Range<Int> = 0..<0,
                        at: (Double) -> (x: Double, y: Double, angle: Double)) -> CameraMotion {
        CameraMotion(aspect: aspect, frames: (0..<n).map { i in
            let t = Double(i) / fps, p = at(t)
            let map = SteadyPath.Move(x: p.x, y: p.y, angle: p.angle).map(aspect: aspect, zoom: 1)
            return .init(time: t, run: run(i), map: lost.contains(i) ? nil : map)
        })
    }

    private func shaky(_ t: Double) -> (x: Double, y: Double, angle: Double) {
        (0.01 * sin(t * 20) + 0.004 * sin(t * 43), 0.008 * sin(t * 26 + 1), 0.006 * sin(t * 17))
    }

    /// Mean second difference of where a thing in the scene is shown: zero for a steady or evenly moving picture.
    private func jerk(_ motion: CameraMotion, _ path: SteadyPath?) -> Double {
        let shown = motion.frames.map { f -> PicturePoint in
            let p = (f.map ?? .identity).apply(PicturePoint(x: 0.3, y: 0.5)), own = PicturePoint(x: p.x, y: p.y / aspect)
            return path?.map(at: f.time).apply(own) ?? own
        }
        var sum = 0.0
        for n in 1..<shown.count - 1 {
            let x = shown[n - 1].x - 2 * shown[n].x + shown[n + 1].x
            let y = shown[n - 1].y - 2 * shown[n].y + shown[n + 1].y
            sum += hypot(x, y)
        }
        return sum / Double(shown.count)
    }

    private func uncovered(_ path: SteadyPath) -> Double {
        path.maps.map { map in
            guard let back = map.inverse else { return 1 }
            return NormalizedRect(x: 0, y: 0, width: 1, height: 1).corners.map(back.apply)
                .map { max(-$0.x, $0.x - 1, -$0.y, $0.y - 1) }.max() ?? 1
        }.max() ?? 1
    }

    @Test(arguments: [0.0, 0.5, 1]) func shakingGoesAndEdgesStayCovered(strength: Double) {
        let camera = motion(150, at: shaky), path = SteadyPath(camera, Stabilization(strength: strength))
        #expect(jerk(camera, path) < jerk(camera, nil) * 0.12)
        #expect(uncovered(path) < 1e-9 && path.zoom > 1.01 && path.zoom <= 1.31)
        #expect(camera.shake > 0.005)
    }

    @Test func aMoveThatDoesNotFitFadesAndNeverShowsAnEdge() {
        // A fast pan across half the scene in the middle of a shaky clip.
        let camera = motion(240) { t in
            let s = shaky(t)
            return (s.x + 0.9 / (1 + exp(-(t - 4) * 9)), s.y, s.angle)
        }
        let path = SteadyPath(camera, Stabilization(strength: 1))
        #expect(uncovered(path) < 1e-9 && path.zoom <= 1.3 + 1e-9)
        // No sudden step anywhere.
        let steps = zip(camera.frames, camera.frames.dropFirst()).map { a, b in
            let p = path.map(at: a.time).apply(PicturePoint(x: 0.5, y: 0.5)), q = path.map(at: b.time).apply(PicturePoint(x: 0.5, y: 0.5))
            return hypot(p.x - q.x, p.y - q.y)
        }
        #expect((steps.max() ?? 1) < 0.04)
    }

    @Test func aSlowPanStaysAPan() {
        let camera = motion(180) { t in (0.03 * t + self.shaky(t).x, 0, 0) }, path = SteadyPath(camera, Stabilization())
        let from = path.map(at: 1.5).apply(PicturePoint(x: 0.5, y: 0.5)), to = path.map(at: 4).apply(PicturePoint(x: 0.5, y: 0.5))
        #expect(abs(from.x - to.x) < 0.04)
        #expect(jerk(camera, path) < jerk(camera, nil) * 0.12)
    }

    @Test func holdingPutsEveryFrameWhereTheChosenOneWas() {
        let camera = motion(120, at: shaky), path = SteadyPath(camera, Stabilization(strength: 1, hold: 2))
        let thing = PicturePoint(x: 0.4, y: 0.6 * aspect)
        let shown = camera.frames.compactMap { f in f.map.map { m -> PicturePoint in
            let p = m.apply(thing)
            return path.map(at: f.time).apply(PicturePoint(x: p.x, y: p.y / aspect))
        } }
        #expect(shown.allSatisfy { hypot($0.x - shown[60].x, $0.y - shown[60].y) < 1e-6 })
        #expect(uncovered(path) < 1e-9)
    }

    @Test func cutsAndLostStretchesAreNotSmoothedOver() {
        // After the cut the picture is elsewhere; between the shots nothing connects them.
        let cut = motion(60, run: { $0 < 30 ? 0 : 1 }) { t in (t < 1 ? 0 : 0.5, 0, 0) }
        #expect(SteadyPath(cut, Stabilization()).maps.allSatisfy { abs($0.tx) < 1e-9 && abs($0.a - 1) < 1e-9 })
        let lost = motion(90, run: { $0 < 45 ? 0 : 1 }, lost: 40..<50, at: shaky), path = SteadyPath(lost, Stabilization())
        #expect(abs(lost.followed - 80.0 / 90) < 1e-9)
        let middle = path.maps[45].apply(PicturePoint(x: 0.5, y: 0.5))
        #expect(abs(middle.x - 0.5) < 1e-9 && abs(middle.y - 0.5) < 1e-9 && uncovered(path) < 1e-9)
        #expect(SteadyPath(motion(20, lost: 0..<20, at: shaky), Stabilization()).maps.allSatisfy { abs($0.a - 1) < 1e-9 && abs($0.tx) < 1e-9 })
    }

    @Test func theCorrectionIsThatOfTheFrameShown() {
        let camera = motion(30, at: shaky), path = SteadyPath(camera, Stabilization())
        #expect(path.map(at: 10.0 / 30 + 0.02) == path.maps[10] && path.map(at: 11.0 / 30 - 0.00002) == path.maps[11])
        #expect(path.map(at: -1) == path.maps[0] && path.map(at: 99) == path.maps[29])
    }

    @Test func readsBack() throws {
        var camera = motion(5, lost: 2..<3, at: shaky)
        camera = try JSONDecoder().decode(CameraMotion.self, from: JSONEncoder().encode(camera))
        #expect(camera.isValid && camera.frames.count == 5 && camera.frames[2].map == nil)
        #expect(try JSONDecoder().decode(CameraMotion.self, from: JSONEncoder().encode(camera)) == camera)
        let setting = try JSONDecoder().decode(Stabilization.self, from: Data(#"{"strength":0.3,"future":1}"#.utf8))
        #expect(setting.strength == 0.3 && setting.hold == nil && setting.extras["future"] != nil)
        #expect(!Stabilization(strength: 2).isValid && !Stabilization(hold: -1).isValid)
    }
}
