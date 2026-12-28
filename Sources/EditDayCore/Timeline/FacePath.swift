import Foundation

/// How the framing goes with the speaker: it stands still while the face stays within a comfort zone, and glides to a new place
/// otherwise. Planned over the whole file, in its own seconds, so splitting or trimming a clip never changes how it is framed.
public struct FacePath: Sendable, Equatable {
    struct Hold: Sendable, Equatable {
        /// The middle of the glide that leads here.
        var from: Double
        /// The picture point in the middle of the frame.
        var at: PicturePoint
    }

    let holds: [Hold]

    /// Seconds a glide takes. The file is known in advance, so half of it comes before the face leaves the zone.
    static let glide = 1.4
    /// The face may wander over twice this, as parts of the frame's width and height, before the framing moves.
    static let zone = (x: 0.1, y: 0.07)
    /// Where the middle of the face belongs, from the top of the frame: the head sits above the middle.
    static let height = 0.4
    /// The face may leave the zone for this long without being followed: a nod, a look aside, a mistake in the measurement.
    static let patience = 1.0

    /// Times the framing moves in `range` of the file. Following someone who walks is one move, however many places it passes.
    public func moves(in range: ClosedRange<Double>) -> Int {
        let starts = holds.dropFirst().map(\.from).filter { $0 > range.lowerBound - Self.glide / 2 && $0 < range.upperBound + Self.glide / 2 }
        return starts.isEmpty ? 0 : 1 + zip(starts, starts.dropFirst()).filter { $1 - $0 > Self.glide }.count
    }

    /// Weighted steps that each glide from 0 to 1, so it can never go past the places it glides between.
    public func center(at time: Double) -> PicturePoint {
        var low = 0, high = holds.count
        while low < high {
            let mid = (low + high) / 2
            if holds[mid].from + Self.glide / 2 <= time { low = mid + 1 } else { high = mid }
        }
        var i = max(0, low - 1), out = holds[i].at
        while i + 1 < holds.count, holds[i + 1].from - Self.glide / 2 < time {
            let x = (time - holds[i + 1].from) / Self.glide + 0.5, part = x * x * (3 - 2 * x)
            out.x += (holds[i + 1].at.x - holds[i].at.x) * part
            out.y += (holds[i + 1].at.y - holds[i].at.y) * part
            i += 1
        }
        return out
    }

    /// Nil when no face was seen. `frameAspect` is the width of the video over its height. A steadied picture is followed as it is
    /// drawn, or the shaking would come back. In a turned picture the head is above the middle of the frame as it is seen.
    public init?(_ track: FaceTrack, frameAspect: Double, steady: SteadyPath? = nil, orientation: ClipOrientation = .init()) {
        guard frameAspect.isFinite, frameAspect > 0 else { return nil }
        let picture = (width: track.width / track.height, height: 1.0)
        let size = orientation.cover(picture: picture, frame: (frameAspect, 1)), lift = (0.5 - Self.height) / size.scale
        let below = (x: orientation.down.x * lift / picture.width, y: orientation.down.y * lift)
        let wanted = track.speaker.map { seen -> (time: Double, at: PicturePoint) in
            let face = PicturePoint(x: seen.face.midX, y: seen.face.midY), shown = steady?.map(at: seen.time).apply(face) ?? face
            func inside(_ v: Double, _ part: Double) -> Double { min(max(v, part / 2), 1 - part / 2) }
            return (seen.time, PicturePoint(x: inside(shown.x + below.x, size.width), y: inside(shown.y + below.y, size.height)))
        }
        guard !wanted.isEmpty else { return nil }
        holds = Self.holds(wanted, zone: (Self.zone.x * size.width, Self.zone.y * size.height))
    }

    private struct Span {
        var low: Double, high: Double
        func with(_ v: Double) -> Self { Self(low: min(low, v), high: max(high, v)) }
        var length: Double { high - low }
    }

    private static func holds(_ wanted: [(time: Double, at: PicturePoint)], zone: (x: Double, y: Double)) -> [Hold] {
        var out: [Hold] = [], i = 0, last = wanted[0].time
        while i < wanted.count {
            var x = Span(low: wanted[i].at.x, high: wanted[i].at.x), y = Span(low: wanted[i].at.y, high: wanted[i].at.y)
            var held = [wanted[i].at], j = i + 1, end = wanted[i].time
            func fits(_ n: Int) -> Bool {
                x.with(wanted[n].at.x).length <= 2 * zone.x + 1e-9 && y.with(wanted[n].at.y).length <= 2 * zone.y + 1e-9
            }
            while j < wanted.count {
                if !fits(j) {
                    // Back soon enough: not followed.
                    var back = j + 1
                    while back < wanted.count, wanted[back].time - wanted[j].time <= patience, !fits(back) { back += 1 }
                    guard back < wanted.count, wanted[back].time - wanted[j].time <= patience else { break }
                    j = back
                }
                x = x.with(wanted[j].at.x); y = y.with(wanted[j].at.y)
                held.append(wanted[j].at); end = wanted[j].time
                j += 1
            }
            // Where the face mostly is: the first steps of a walk do not count for the time before it.
            func place(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
            let from = wanted[i].time
            // After a while without a face the framing is there before the face is.
            let start = out.isEmpty ? from : from - last > glide ? from - glide / 2 : (last + from) / 2
            out.append(Hold(from: start, at: PicturePoint(x: place(held.map(\.x)), y: place(held.map(\.y)))))
            last = end
            i = j
        }
        return out
    }
}

extension FacePath {
    /// The name of a cut's path inside the speaker's part of a split screen, which has another shape than the whole picture.
    public static func key(cut: String, in split: SplitLayout) -> String {
        "\(cut) in \(split.side.rawValue) \(split.speaker.width)x\(split.speaker.height)"
    }
}
