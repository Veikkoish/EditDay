import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Metal
import Synchronization

/// The one compositor shared by preview and export. AVFoundation instantiates it (no init injection);
/// captions and stills come from `OverlayRegistry` via the render id in each `EditDayInstruction`.
/// Layer order: A (talent) → cutaway (cover-fit into its box) → caption. Layout C: black → background → A masked
/// by its matte track → cutaway → caption (`+Cutout`). Each image layer is drawn scaled into the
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
        case still(String)
        /// A camera cutaway's still at its own pixels, not placed (`+Camera`).
        case picture(String)
        case background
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
        let bounds = CGRect(origin: .zero, size: canvas)
        var image = CIImage(color: .black).cropped(to: bounds)
        // Match the rounded millisecond shown by the inspector, including 33.333 ms frame edges.
        let ms = Int((request.compositionTime.seconds * 1000).rounded())
        let section = instruction.sections.first { $0.startMs <= ms && ms < $0.endMs }
        let grades = LiveGrades.current(instruction.renderID) ?? instruction.grades
        let steady = LiveSteady.current(instruction.renderID) ?? instruction.steady
        let graphics = instruction.cutaways.compactMap {
            cutawayImage($0, request: request, renderID: instruction.renderID, canvas: canvas, grades: grades, steady: steady)
        }
        let behind = section?.mode == .cutout && section?.graphicsBehind == true
        if let section {
            image = Self.sectionBackground(section, bounds: bounds)
            if behind { for graphic in graphics { image = graphic.composited(over: image) } }
        }
        if section?.mode != .hidden, !instruction.pictureHidden, instruction.trackID != kCMPersistentTrackID_Invalid,
           let frame = picture(instruction.trackID, request) {
            let moved = steady.map(cut: instruction.cutID, at: instruction.sourceTime(at: request.compositionTime))
            var person = Self.fill(frame, transform: instruction.preferredTransform,
                                   naturalSize: instruction.naturalSize, canvas: canvas, steady: moved)
            if let id = instruction.cutID { person = Self.graded(person, by: grades, of: GradeSet.key(cut: id), canvas: canvas) }
            let zoom = instruction.zoom(at: request.compositionTime)
            let marks = { self.clipMarks(instruction, on: $0, time: request.compositionTime, zoom: zoom, canvas: canvas, steady: moved) }
            if let section {
                // In a section the picture is moved and scaled, and its marks with it.
                if let subject = sectionSubject(section, person: person, cutout: instruction.cutout,
                                                request: request, canvas: canvas, zoom: zoom, steady: moved, marks: marks) {
                    image = subject.composited(over: image)
                } else if instruction.cutout != nil {
                    request.finish(with: NSError(domain: "EditDayCompositor", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Missing person matte at \(request.compositionTime.seconds) s.",
                    ]))
                    return
                }
            } else if let cutout = instruction.cutout, cutout.background != nil,
               let masked = cutoutImage(cutout, person: person, request: request, renderID: instruction.renderID,
                                        canvas: canvas, zoom: zoom, steady: moved) {
                image = marks(masked)
            } else {
                image = marks(Self.zoom(person, scale: zoom, canvas: canvas).composited(over: image))
            }
        }
        if !behind { for graphic in graphics { image = graphic.composited(over: image) } }
        FrameTap.take(image, renderID: instruction.renderID, canvas: canvas)
        if let caption = captionLayer(instruction, time: request.compositionTime, canvas: canvas) {
            image = caption.composited(over: image)
        }
        do {
            let output = try request.renderContext.makeMutablePixelBuffer()
            output.withUnsafeBuffer { buffer in
                Self.ciContext.render(image, to: buffer, bounds: bounds, colorSpace: nil)
            }
            request.finish(withComposedPixelBuffer: CVReadOnlyPixelBuffer(output))
        } catch {
            request.finish(with: error)
        }
    }

    /// The clip's own grade, then the whole video's. `scale` is how much the image is still to be enlarged, so that
    /// sharpening is as wide on the canvas however large the file is.
    static func graded(_ image: CIImage, by grades: GradeSet, of clip: String, canvas: CGSize, scale: Double = 1) -> CIImage {
        let unit = canvas.width / 1080 / scale
        let own = grades.clips[clip]?.draw(image, unit: unit) ?? image
        return grades.withoutVideo.contains(clip) ? own : grades.video?.draw(own, unit: unit) ?? own
    }

    static func graded(_ image: CIImage, _ cutaway: CutawayLayer, _ grades: GradeSet, canvas: CGSize, scale: Double = 1) -> CIImage {
        graded(image, by: grades, of: cutaway.id, canvas: canvas, scale: scale)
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
                     steady: AffineMap? = nil) -> CIImage
    {
        fill(frame, transform: t, naturalSize: naturalSize, into: CGRect(origin: .zero, size: canvas), steady: steady)
    }

    /// Source frame → upright → `crop` (normalized, top-left origin, of the upright frame; nil = all) →
    /// scale-to-fill `rect` (CI space, bottom-left origin) → center crop to `rect`.
    static func fill(_ frame: CIImage, transform t: CGAffineTransform, naturalSize: CGSize, into rect: CGRect,
                     crop: NormalizedRect? = nil, steady: AffineMap? = nil) -> CIImage
    {
        var image = upright(frame, transform: t, naturalSize: naturalSize, steady: steady)
        if let crop { image = Self.crop(image, to: crop) }
        let w = image.extent.width, h = image.extent.height
        guard w > 0, h > 0 else { return image }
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
