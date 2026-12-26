import Foundation

/// How the camera moved through a file, measured once: for each frame, where the first picture of its run went.
/// Lengths are in picture widths, so a turn is a turn whatever the shape of the picture.
public struct CameraMotion: Codable, Sendable, Equatable {
    public struct Frame: Codable, Sendable, Equatable {
        /// Seconds in the file.
        public var time: Double
        /// Frames of one run follow from each other. A hard cut, or a stretch nothing was recognised in, starts a new one.
        public var run: Int
        /// From the run's first frame to this one; nil = lost.
        public var map: AffineMap?

        public init(time: Double, run: Int, map: AffineMap?) { self.time = time; self.run = run; self.map = map }

        /// One short line per frame: time, run, and unless lost a b tx ty.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer(), n = try c.decode(String.self).split(separator: " ").compactMap { Double($0) }
            guard n.count == 2 || n.count == 6, let run = Int(exactly: n[1]) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "a frame has 2 or 6 numbers")
            }
            self.init(time: n[0], run: run, map: n.count == 2 ? nil : AffineMap(a: n[2], b: n[3], c: -n[3], d: n[2], tx: n[4], ty: n[5]))
        }

        public func encode(to encoder: any Encoder) throws {
            func f(_ v: Double) -> String { "\((v * 1e7).rounded() / 1e7)" }
            var c = encoder.singleValueContainer()
            try c.encode(([f(time), "\(run)"] + (map.map { [$0.a, $0.b, $0.tx, $0.ty].map(f) } ?? [])).joined(separator: " "))
        }
    }

    /// Height of the upright picture over its width.
    public var aspect: Double
    public var frames: [Frame]

    public init(aspect: Double, frames: [Frame]) { self.aspect = aspect; self.frames = frames }

    public var isValid: Bool {
        aspect.isFinite && aspect > 0 && !frames.isEmpty && zip(frames, frames.dropFirst()).allSatisfy { $0.time < $1.time }
            && frames.allSatisfy { $0.time.isFinite && ($0.map.map { $0.isFinite && $0.determinant > 1e-6 } ?? true) }
    }

    /// Part of the frames the camera could be followed in.
    public var followed: Double { frames.isEmpty ? 0 : Double(frames.filter { $0.map != nil }.count) / Double(frames.count) }
    /// Below this there is nothing to go by.
    public static let leastFollowed = 0.6

    /// How much the picture jumps about its own smooth path, in picture widths (root mean square).
    public var shake: Double {
        let moves = SteadyPath.corrections(self, reach: 0.15).compactMap { $0 }
        guard !moves.isEmpty else { return 0 }
        return (moves.reduce(0) { $0 + $1.x * $1.x + $1.y * $1.y + pow($1.angle * 0.4, 2) } / Double(moves.count)).squareRoot()
    }

    /// Less than this is not visible on a phone.
    public static let steady = 0.0006
}
