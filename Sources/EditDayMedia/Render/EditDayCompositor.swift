import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Metal
import Synchronization

extension CGSize {
    /// What strokes, softness and sharpening are measured on, so that they look alike in every shape and size of the video.
    var shorterSide: Double { min(width, height) }
}

/// The one compositor shared by preview and export. AVFoundation instantiates it (no init injection);
/// captions and stills come from `OverlayRegistry` via the render id in each `EditDayInstruction`.
/// Layer order: A (talent) → cutaway (cover-fit into its box) → caption. Layout C: black → background → A masked
/// by its matte track → cutaway → caption (`+Cutout`). What is below the caption is drawn in `+Main`, where a
/// transition mixes two main clips (`+Transition`). Each image layer is drawn scaled into the
/// frame its provider returns; the compositor does no layout of its own.
///
/// Concurrency: the class is `Sendable` without `@unchecked`: all stored properties are immutable and Sendable
/// (a serial DispatchQueue, a Mutex-protected state, and a process-wide Metal CIContext, which is thread-safe and
/// `NS_SWIFT_SENDABLE`). `AVAsynchronousVideoCompositionRequest` is Sendable too, so requests hop onto the private
/// serial queue safely. Cancellation bumps a generation counter; queued work from an older generation is finished
/// as cancelled.
final class EditDayCompositor: NSObject, AVVideoCompositing, Sendable {
    enum Layer: Hashable {
        case caption(Int)
        case captionPart(Int, CaptionPart)
        case still(String)
        /// A camera cutaway's still at its own pixels, not placed (`+Camera`).
        case picture(String)
        case background

        /// Index of the caption it draws, or a part of.
        var caption: Int? {
            switch self {
            case .caption(let index), .captionPart(let index, _): index
            default: nil
            }
        }
    }

    struct CacheKey: Hashable {
        let renderID: UUID
        /// `OverlayRegistry` generation of the provider that produced the entry.
        let generation: UInt64
        let layer: Layer
        let width: Int
        let height: Int
    }

    struct State {
        var generation = 0
        /// Layer images per (render, provider generation, layer, canvas), already placed on the canvas (CI space)
        /// but without motion. `nil` remembers "provider returned nothing"; "no provider registered" is never cached.
        var layers: [CacheKey: CIImage?] = [:]
        /// The last drawn raster of each highlight, reused while neither the mark nor the camera changes.
        var marks: [MarkKey: MarkRaster] = [:]
    }

    /// Shared Metal-backed context. Color management is off (pass-through): sources are Rec.709 BGRA (HDR
    /// and the like go through `Rec709Converter`), captions are sRGB, and the writer tags the output as 709, so
    /// values are composited as-is with no gamut/gamma conversion and match the source exactly.
    static let ciContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    private static let bgra: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    private let queue = DispatchQueue(label: "editday.compositor", qos: .userInitiated)
    let state = Mutex(State())
    let converter = Rec709Converter()

    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.bgra }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.bgra }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let generation = state.withLock { $0.generation }
        if let id = (request.videoCompositionInstruction as? EditDayInstruction)?.renderID { DrawnFrames.note(id, request) }
        queue.async { [self] in
            guard state.withLock({ $0.generation }) == generation else {
                request.finishCancelledRequest()
                return
            }
            autoreleasepool { render(request) }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        state.withLock { $0.generation &+= 1 }
    }

    private func render(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? EditDayInstruction else {
            request.finish(with: NSError(domain: "EditDayCompositor", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "unexpected instruction type",
            ]))
            return
        }
        let canvas = request.renderContext.size
        let frame = FrameContext(request: request, instruction: instruction, canvas: canvas,
                                 grades: LiveGrades.current(instruction.renderID) ?? instruction.grades,
                                 steady: LiveSteady.current(instruction.renderID) ?? instruction.steady)
        var image: CIImage
        do { image = try mainTrack(frame) } catch {
            request.finish(with: NSError(domain: "EditDayCompositor", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Missing person matte at \(request.compositionTime.seconds) s.",
            ]))
            return
        }
        FrameTap.take(image, renderID: instruction.renderID, canvas: canvas)
        if let caption = captionLayer(instruction, time: request.compositionTime, canvas: canvas) {
            image = caption.composited(over: image)
        }
        do {
            let output = try request.renderContext.makeMutablePixelBuffer()
            output.withUnsafeBuffer { buffer in
                Self.ciContext.render(image, to: buffer, bounds: frame.bounds, colorSpace: nil)
            }
            request.finish(withComposedPixelBuffer: CVReadOnlyPixelBuffer(output))
        } catch {
            request.finish(with: error)
        }
    }

    /// The clip's own grade, then the whole video's. `scale` is how much the image is still to be enlarged, so that
    /// sharpening is as wide on the canvas however large the file is. `strokes` is the shorter side of the whole video, in the pixels drawn.
    static func graded(_ image: CIImage, by grades: GradeSet, of clip: String, strokes: Double, scale: Double = 1) -> CIImage {
        let unit = strokes / 1080 / scale
        let own = grades.clips[clip]?.draw(image, unit: unit) ?? image
        return grades.withoutVideo.contains(clip) ? own : grades.video?.draw(own, unit: unit) ?? own
    }

    static func graded(_ image: CIImage, _ cutaway: CutawayLayer, _ grades: GradeSet, canvas: CGSize, scale: Double = 1) -> CIImage {
        graded(image, by: grades, of: cutaway.id, strokes: canvas.shorterSide, scale: scale)
    }

    /// Zoom about the center of the canvas, keeping picture and matte registered.
    static func zoom(_ image: CIImage, scale: Double, canvas: CGSize) -> CIImage {
        guard scale != 1 else { return image }
        let bounds = CGRect(origin: .zero, size: canvas)
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: canvas.width * (1 - scale) / 2,
                                          ty: canvas.height * (1 - scale) / 2)
        return image.cropped(to: bounds).transformed(by: transform).cropped(to: bounds)
    }

    /// Source frame → upright (preferredTransform applied once) → scale-to-fill → center crop to `canvas`.
    static func fill(_ frame: CIImage, transform t: CGAffineTransform, naturalSize: CGSize, canvas: CGSize,
                     steady: AffineMap? = nil, view: CameraView? = nil, fits: Bool = false) -> CIImage
    {
        fill(frame, transform: t, naturalSize: naturalSize, into: CGRect(origin: .zero, size: canvas), steady: steady, view: view, fits: fits)
    }

    /// Source frame → upright → `crop` (normalized, top-left origin, of the upright frame; nil = all) →
    /// scale-to-fill `rect` (CI space, bottom-left origin) → crop to `rect`: its center, or what `view` looks at. `fits`: the view
    /// shows all of the picture, and what is around it stays see-through.
    static func fill(_ frame: CIImage, transform t: CGAffineTransform, naturalSize: CGSize, into rect: CGRect,
                     crop: NormalizedRect? = nil, steady: AffineMap? = nil, view: CameraView? = nil, fits: Bool = false) -> CIImage
    {
        var image = upright(frame, transform: t, naturalSize: naturalSize, steady: steady)
        if let crop { image = Self.crop(image, to: crop) }
        let w = image.extent.width, h = image.extent.height
        guard w > 0, h > 0 else { return image }
        if let view {
            // Moved and enlarged in one go, so the picture is sampled once. It may lie against its very edge.
            let placement = PicturePlacement(box: rect, pictureSize: image.extent.size, view: view)
            guard fits else { return image.clampedToExtent().transformed(by: placement.transform).cropped(to: rect) }
            // Straight edges lie on whole pixels: half a pixel would be a faint line along the canvas.
            guard view.rotation.truncatingRemainder(dividingBy: 90) == 0 else {
                return image.transformed(by: placement.transform, highQualityDownsample: true).cropped(to: rect)
            }
            let area = CGRect(origin: .zero, size: image.extent.size).applying(placement.transform)
            let x = area.minX.rounded(), y = area.minY.rounded()
            return image.clampedToExtent().transformed(by: placement.transform, highQualityDownsample: true)
                .cropped(to: CGRect(x: x, y: y, width: area.maxX.rounded() - x, height: area.maxY.rounded() - y).intersection(rect))
        }
        let scale = max(rect.width / w, rect.height / h)
        let tx = rect.minX + (rect.width - w * scale) / 2, ty = rect.minY + (rect.height - h * scale) / 2
        image = image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
        return image.cropped(to: rect)
    }

    /// Source frame without decoder padding, `preferredTransform` applied, extent at the origin. The one place a picture
    /// is steadied: inside its own frame, so whatever comes after (crop, fit, camera) works as on any other picture.
    static func upright(_ frame: CIImage, transform t: CGAffineTransform, naturalSize: CGSize, steady: AffineMap? = nil) -> CIImage {
        var image = frame
        // Decoders may hand out padded buffers (e.g. 1920×1088 for 1080p HEVC). The padding is at the bottom of the
        // buffer, which is CI y ∈ [0, pad), so keep the top `naturalSize` rows.
        let extent = image.extent
        if naturalSize.width > 0, naturalSize.height > 0,
           extent.width > naturalSize.width + 0.5 || extent.height > naturalSize.height + 0.5 {
            let crop = CGRect(x: extent.minX, y: extent.maxY - naturalSize.height,
                              width: naturalSize.width, height: naturalSize.height)
            image = image.cropped(to: crop)
        }
        // preferredTransform is in AVFoundation's top-left/y-down space; CI is bottom-left/y-up. Conjugating by the
        // y-flip negates b and c; the translation is dropped and replaced by moving the result's origin to (0, 0).
        let upright = CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d, tx: 0, ty: 0)
        image = image.transformed(by: upright)
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        return steady.map { Self.steadied(image, by: $0) } ?? image
    }

    /// The part `crop` (normalized, top-left origin) of `image` (extent at the origin), moved back to the origin.
    static func crop(_ image: CIImage, to crop: NormalizedRect) -> CIImage {
        let w = image.extent.width, h = image.extent.height
        let rect = CGRect(x: crop.x * w, y: h - crop.maxY * h, width: crop.width * w, height: crop.height * h)
        let cropped = image.cropped(to: rect)
        return cropped.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }
}
