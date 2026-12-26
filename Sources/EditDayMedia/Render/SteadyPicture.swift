import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Synchronization

/// How the pictures of a timeline are steadied: a path per clip, for the clips that have one.
public struct SteadySet: Sendable, Equatable {
    private var paths: [String: SteadyPath] = [:]

    public init() {}
    public var isEmpty: Bool { paths.isEmpty }

    public subscript(cut id: String) -> SteadyPath? {
        get { paths[GradeSet.key(cut: id)] }
        set { paths[GradeSet.key(cut: id)] = newValue }
    }

    public subscript(cutaway id: String) -> SteadyPath? {
        get { paths[id] }
        set { paths[id] = newValue }
    }

    func map(cut id: String?, at time: Double) -> AffineMap? { id.flatMap { self[cut: $0] }?.map(at: time) }

    func map(_ cutaway: CutawayLayer, at time: CMTime) -> AffineMap? {
        guard let path = self[cutaway: cutaway.id], let at = cutaway.fileTime(at: time) else { return nil }
        return path.map(at: at)
    }
}

/// Paths of previews that are being adjusted or compared, by render id. An instruction's own apply until a set is put here.
public enum LiveSteady {
    private static let sets = Mutex<[UUID: SteadySet]>([:])
    public static func set(_ steady: SteadySet, for renderID: UUID) { sets.withLock { $0[renderID] = steady } }
    public static func remove(_ renderID: UUID) { sets.withLock { _ = $0.removeValue(forKey: renderID) } }
    static func current(_ renderID: UUID) -> SteadySet? { sets.withLock { $0[renderID] } }
}

extension EditDayCompositor {
    /// `image` (extent at the origin) moved inside its own frame. `map` counts from the top left, Core Image from the bottom.
    static func steadied(_ image: CIImage, by map: AffineMap) -> CIImage {
        let frame = image.extent, w = frame.width, h = frame.height
        guard w > 0, h > 0, map != .identity else { return image }
        return image.clampedToExtent().transformed(by: CGAffineTransform(
            a: map.a, b: -map.b * h / w, c: -map.c * w / h, d: map.d,
            tx: w * (map.c + map.tx), ty: h * (1 - map.d - map.ty))).cropped(to: frame)
    }
}
