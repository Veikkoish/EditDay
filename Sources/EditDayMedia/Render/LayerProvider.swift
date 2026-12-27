import CoreGraphics
import EditDayCore
import Foundation
import Synchronization

/// An image layer and where it goes: `frame` is in canvas pixels, top-left origin. The compositor draws `image`
/// scaled into `frame` (it never positions layers itself).
public struct OverlayImage: Sendable {
    public let image: CGImage
    public let frame: CGRect

    public init(image: CGImage, frame: CGRect) { self.image = image; self.frame = frame }
}

/// Supplies image layers to `EditDayCompositor` (layer order: A → cutaway → caption).
///
/// - `caption`: `index` indexes `RenderTimeline.captions`; `text` is that caption's text.
/// - `still`: the photo of the cutaway `cutawayID` (`RenderTimeline.Cutaway.id`), framed for its placement
///   (cover-fit frames may extend past the canvas; the compositor crops). Return nil for a missing or unreadable
///   asset: the A roll then shows through.
///
/// `canvas` is the render size (540×960 preview, 1080×1920 final). Calls happen on the compositor's private
/// serial queue (never the cooperative pool), so decoding here is fine. The compositor caches each result per
/// (render id, registration, layer, canvas), so each is called about once per render; motion (slow push) is
/// applied per frame after the cache.
/// - `background`: the image background of a cutout project, framed for the canvas (nil = none, or not an image).
///   Only asked for instructions that carry a cutout with a `.still` background; cached per canvas like stills.
public protocol LayerProvider: Sendable {
    func caption(index: Int, text: String, canvas: CGSize) -> OverlayImage?
    /// One picture of a caption that is drawn word by word (`CaptionMoment`). Cached like the others, per part.
    func caption(index: Int, text: String, words: [CaptionWord], part: CaptionPart, canvas: CGSize) -> OverlayImage?
    func still(cutawayID: String, canvas: CGSize) -> OverlayImage?
    func background(canvas: CGSize) -> OverlayImage?
}

extension LayerProvider {
    public func caption(index: Int, text: String, words: [CaptionWord], part: CaptionPart, canvas: CGSize) -> OverlayImage? {
        caption(index: index, text: text, canvas: canvas)
    }

    public func background(canvas: CGSize) -> OverlayImage? { nil }
}

/// Process-wide registry of layer providers keyed by render id. AVFoundation instantiates the compositor class
/// itself, so providers are looked up through the render id carried by each instruction.
/// Every `register` gets a new generation; the compositor keys its layer cache by it, so re-registering a render
/// id (or unregistering it) never serves images from the previous provider.
public enum OverlayRegistry {
    struct Entry: Sendable {
        let provider: any LayerProvider
        let generation: UInt64
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        var nextGeneration: UInt64 = 1
    }

    private static let state = Mutex(State())

    public static func register(_ provider: any LayerProvider, for renderID: UUID) {
        state.withLock {
            $0.entries[renderID] = Entry(provider: provider, generation: $0.nextGeneration)
            $0.nextGeneration &+= 1
        }
    }

    /// Removes the provider; compositors stop using (and drop) cached layers for `renderID`.
    public static func unregister(_ renderID: UUID) {
        state.withLock { _ = $0.entries.removeValue(forKey: renderID) }
    }

    public static func provider(for renderID: UUID) -> (any LayerProvider)? {
        entry(for: renderID)?.provider
    }

    static func entry(for renderID: UUID) -> Entry? {
        state.withLock { $0.entries[renderID] }
    }
}
