import CoreGraphics
import EditDayCore
import Foundation
import Vision

/// Finds the faces in a whole video, a few times a second. On this Mac, with Apple's Vision.
public struct FaceFinder: Sendable {
    /// Vision has a type of the same name.
    public typealias Face = EditDayCore.NormalizedRect

    /// Seconds between two looks. Framing moves slowly, so more would only take longer.
    public static let every = 0.2
    static let longSide = 800

    private let detect: @Sendable (CGImage) async -> [Face]

    /// `detect`: the faces of an upright picture, in fractions from its top left.
    public init(detect: @escaping @Sendable (CGImage) async -> [Face] = { await Self.faces(in: $0) }) { self.detect = detect }

    public func analyze(url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws(VisionError) -> FaceTrack {
        let size = try await GrayVideo(url: url).info().size, detect = detect
        let found = try await FrameSampler.sample(url: url, every: Self.every, maxSide: Self.longSide, progress: progress) { await detect($0) }
        return FaceTrack(width: size.width, height: size.height, samples: found.samples.map { .init(time: $0.t, faces: $0.value) })
    }

    public static func faces(in image: CGImage) async -> [Face] {
        await BlockingIO.run {
            let request = VNDetectFaceRectanglesRequest()
            guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
            return (request.results ?? []).filter { $0.confidence >= 0.5 }.map { fromTop($0.boundingBox) }
        }
    }

    /// Vision counts from the bottom.
    static func fromTop(_ box: CGRect) -> Face {
        Face(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}
