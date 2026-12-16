import CoreGraphics
import EditDayCore
import Foundation
import Synchronization

/// Supplies caption overlays to `EditDayCompositor`.
///
/// `index` indexes `RenderTimeline.captions`; `text` is that caption's text; `canvas` is the render size
/// (540×960 for preview, 1080×1920 for final), so the provider rasterizes at output resolution.
///
/// Placement rule: a canvas-sized image is drawn at the canvas origin (preferred: the rasterizer owns the
/// layout). Any other size is drawn unscaled, centered horizontally, with its vertical center at
/// `CaptionStyle.default.centerY` of the canvas height measured from the top.
/// The compositor caches the returned image per (render id, index, canvas), so this is called once per card.
public protocol OverlayProvider: Sendable {
    func captionImage(index: Int, text: String, canvas: CGSize) -> CGImage?
}

/// Process-wide registry of overlay providers keyed by render id. AVFoundation instantiates the
/// compositor class itself, so providers are looked up through the render id carried by each instruction.
/// Every `register` gets a new generation; the compositor keys its caption cache by it, so re-registering a render
/// id (or unregistering it) never serves images from the previous provider.
public enum OverlayRegistry {
    struct Entry: Sendable {
        let provider: any OverlayProvider
        let generation: UInt64
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        var nextGeneration: UInt64 = 1
    }

    private static let state = Mutex(State())

    public static func register(_ provider: any OverlayProvider, for renderID: UUID) {
        state.withLock {
            $0.entries[renderID] = Entry(provider: provider, generation: $0.nextGeneration)
            $0.nextGeneration &+= 1
        }
    }

    /// Removes the provider; compositors stop using (and drop) cached captions for `renderID`.
    public static func unregister(_ renderID: UUID) {
        state.withLock { _ = $0.entries.removeValue(forKey: renderID) }
    }

    public static func provider(for renderID: UUID) -> (any OverlayProvider)? {
        entry(for: renderID)?.provider
    }

    static func entry(for renderID: UUID) -> Entry? {
        state.withLock { $0.entries[renderID] }
    }
}
