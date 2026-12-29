import CoreGraphics
import EditDayCore
import Foundation
import Synchronization

/// What a preview shows of an overlay that is being changed, before its real picture is made.
public struct LivePicture: Sendable {
    /// Drawn in place of the overlay's own, filling its box. Nil = its own.
    public var image: CGImage?
    /// Nil = its own place.
    public var transform: OverlayTransform?

    public init(image: CGImage? = nil, transform: OverlayTransform? = nil) { self.image = image; self.transform = transform }
}

/// By render id, then by overlay. Only previews put something here, so an export never sees it.
public enum LivePictures {
    private static let all = Mutex<[UUID: [String: LivePicture]]>([:])
    public static func set(_ pictures: [String: LivePicture], for renderID: UUID) { all.withLock { $0[renderID] = pictures.isEmpty ? nil : pictures } }
    public static func remove(_ renderID: UUID) { all.withLock { _ = $0.removeValue(forKey: renderID) } }
    static func current(_ renderID: UUID, _ overlay: String) -> LivePicture? { all.withLock { $0[renderID]?[overlay] } }
}
