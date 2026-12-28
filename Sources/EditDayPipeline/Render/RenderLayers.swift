import CoreGraphics
import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation
import ImageIO

/// The only factory for the compositor's layer provider (captions + cutaway stills). Preview, still frames and
/// export all register through it, so the three render the same layers.
public enum RenderLayers {
    /// Keeps the provider registered for `renderID`; unregisters on `unregister()` or deinit, whichever is first.
    /// Hold it for as long as the composition renders (player item alive, export running).
    public final class Registration: Sendable {
        public let renderID: UUID

        init(renderID: UUID) { self.renderID = renderID }

        public func unregister() { OverlayRegistry.unregister(renderID) }

        deinit { OverlayRegistry.unregister(renderID) }
    }

    /// `background` is `BackgroundResolver`'s result; only an image background is drawn by the provider (video and
    /// motion backgrounds are composition tracks).
    public static func register(inputs: RenderInputs, renderID: UUID,
                                background: ResolvedBackground? = nil) -> Registration {
        var stills: [String: RenderLayerProvider.Still] = [:]
        for c in inputs.timeline.cutaways where c.kind == "photo" {
            guard let url = inputs.cutawayAssets[c.id] else { continue }
            stills[c.id] = .init(url: url, placement: c.placement, crop: c.validCrop,
                                zoom: c.camera.map(CameraPath.maxZoom))
        }
        var seams: [Int: CaptionPlace] = [:]
        if !inputs.seamPlacements.isEmpty {
            for (i, caption) in inputs.timeline.shownCaptions.enumerated() where inputs.timeline.seam(of: caption) != nil {
                seams[i] = inputs.look(of: caption)
            }
        }
        let provider = RenderLayerProvider(style: inputs.drawnStyle, captionPlacement: inputs.captionPlacement, seams: seams,
                                           stills: stills,
                                           background: background.flatMap { b in
                                               b.kind == .image
                                                   ? .init(url: b.url, placement: .fullFrame, crop: b.crop) : nil
                                           })
        OverlayRegistry.register(provider, for: renderID)
        return Registration(renderID: renderID)
    }
}

/// Captions from `CaptionRasterizer` (framed by `SafeArea.captionFrame`), stills decoded with ImageIO and framed by
/// `SafeArea.coverRect`. Called on the compositor's serial queue, never on the cooperative pool.
final class RenderLayerProvider: LayerProvider {
    struct Still: Sendable {
        let url: URL
        let placement: LayerPlacement
        /// Validated `params.crop` of the upright image (applied before cover-fit), nil = whole image.
        var crop: NormalizedRect? = nil
        /// Closest zoom of its camera path, nil without one. The still is decoded that much sharper.
        var zoom: Double? = nil
    }

    /// Stills are decoded this much larger than their frame so the slow push (up to 1.04×) never upsamples.
    static let pushHeadroom = 1.04
    /// Upper bound of a still's decoded long side, whatever the image's aspect.
    static let maxDecodeSide = 4096.0
    /// The same bound for a still a camera moves over.
    static let maxCameraDecodeSide = 8192.0

    /// A 4K canvas needs more: a horizontal photo that fills 2160×3840 is 6830 wide. Such an export keeps only the stills on screen.
    static func decodeLimit(canvas: CGSize) -> Double {
        ExportSize.isLarge(canvas) ? maxCameraDecodeSide : maxDecodeSide
    }

    static func decodeSide(frame: CGSize, limit: Double = maxDecodeSide) -> Double {
        min(limit, max(1, (max(frame.width, frame.height) * pushHeadroom).rounded(.up)))
    }

    private let usual: CaptionPlace
    /// Captions on the seam of a split screen, by their index.
    private let seams: [Int: CaptionPlace]
    private let stills: [String: Still]
    private let backgroundStill: Still?
    private let rasterizer = CaptionRasterizer()

    init(style: CaptionStyle, captionPlacement: LayerPlacement, seams: [Int: CaptionPlace] = [:], stills: [String: Still], background: Still? = nil) {
        usual = CaptionPlace(style: style, placement: captionPlacement); self.seams = seams; self.stills = stills
        backgroundStill = background
    }

    /// The image background, cover-fit to the canvas. Nil without one or when the file is unreadable.
    func background(canvas: CGSize) -> OverlayImage? {
        backgroundStill.flatMap { Self.image($0, canvas: canvas) }
    }

    func caption(index: Int, text: String, canvas: CGSize) -> OverlayImage? {
        let place = seams[index] ?? usual
        let r = rasterizer.render(text: text, style: place.style, placement: place.placement, canvas: canvas)
        return OverlayImage(image: r.image, frame: r.frame)
    }

    func caption(index: Int, text: String, words: [CaptionWord], part: CaptionPart, canvas: CGSize) -> OverlayImage? {
        let place = seams[index] ?? usual
        return rasterizer.render(text: text, words: words, part: part, style: place.style, placement: place.placement, canvas: canvas)
            .map { OverlayImage(image: $0.image, frame: $0.frame) }
    }

    /// Nil for an unknown id or a missing/unreadable file (the A roll then shows through).
    func still(cutawayID: String, canvas: CGSize) -> OverlayImage? {
        stills[cutawayID].flatMap { Self.image($0, canvas: canvas) }
    }

    static func image(_ still: Still, canvas: CGSize) -> OverlayImage? {
        guard canvas.width > 0, canvas.height > 0,
              let source = CGImageSourceCreateWithURL(still.url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, pw > 0, ph > 0
        else { return nil }
        // EXIF orientations 5–8 swap width and height once applied.
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let crop = still.crop ?? .full
        let aspect = ((5...8).contains(orientation) ? ph / pw : pw / ph) * crop.width / crop.height
        let W = Double(canvas.width), H = Double(canvas.height)
        let rect = SafeArea.coverRect(imageAspect: aspect, box: still.placement.box, canvasAspect: W / H)
        let frame = CGRect(x: rect.x * W, y: rect.y * H, width: rect.width * W, height: rect.height * H)
        // Decoded so that the cropped part (not the whole image) reaches the frame's size.
        let shown = min(crop.width, crop.height)
        let maxSide: Double
        if let zoom = still.zoom {
            let wanted = Double(max(frame.width, frame.height)) * Self.pushHeadroom * max(1, zoom) / shown
            maxSide = max(1, min(Self.maxCameraDecodeSide, max(pw, ph), wanted.rounded(.up)))
        } else {
            let limit = Self.decodeLimit(canvas: canvas)
            maxSide = min(limit, Self.decodeSide(frame: frame.size, limit: limit) / shown)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(PhotoColor.sRGB) else { return nil }
        guard still.crop != nil else { return OverlayImage(image: image, frame: frame) }
        let w = Double(image.width), h = Double(image.height)
        let part = CGRect(x: crop.x * w, y: crop.y * h, width: crop.width * w, height: crop.height * h).integral
        guard let cropped = image.cropping(to: part) else { return nil }
        return OverlayImage(image: cropped, frame: frame)
    }
}
