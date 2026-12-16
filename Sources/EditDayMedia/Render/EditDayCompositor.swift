import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Metal
import Synchronization

/// The one compositor shared by preview and export. AVFoundation instantiates it (no init injection);
/// captions come from `OverlayRegistry` via the render id in each `EditDayInstruction`.
///
/// Concurrency: the class is `Sendable` without `@unchecked`: all stored properties are immutable and Sendable
/// (a serial DispatchQueue, a Mutex-protected state, and a process-wide Metal CIContext, which is thread-safe and
/// `NS_SWIFT_SENDABLE`). `AVAsynchronousVideoCompositionRequest` is Sendable too, so requests hop onto the private
/// serial queue safely. Cancellation bumps a generation counter; queued work from an older generation is finished
/// as cancelled.
final class EditDayCompositor: NSObject, AVVideoCompositing, Sendable {
    private struct CacheKey: Hashable {
        let renderID: UUID
        /// `OverlayRegistry` generation of the provider that produced the entry.
        let generation: UInt64
        let index: Int
        let width: Int
        let height: Int
    }

    private struct State {
        var generation = 0
        /// Caption images per (render, provider generation, card, canvas). `nil` remembers "provider returned
        /// nothing"; "no provider registered" is never cached.
        var captions: [CacheKey: CIImage?] = [:]
    }

    /// Shared Metal-backed context. Color management is off (pass-through): sources are Rec.709 BGRA (the
    /// composition asks AVFoundation for 709), captions are sRGB, and the writer tags the output as 709, so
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
    private let state = Mutex(State())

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
        if instruction.trackID != kCMPersistentTrackID_Invalid,
           let source = request.sourceReadOnlyPixelBuffer(byTrackID: instruction.trackID) {
            let frame = source.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
            image = Self.fill(frame, transform: instruction.preferredTransform,
                              naturalSize: instruction.naturalSize, canvas: canvas).composited(over: image)
        }
        if let caption = captionOverlay(instruction, time: request.compositionTime, canvas: canvas) {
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

    /// Source frame → upright (preferredTransform applied once) → scale-to-fill → center crop to `canvas`.
    static func fill(_ frame: CIImage, transform t: CGAffineTransform, naturalSize: CGSize, canvas: CGSize)
        -> CIImage
    {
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
        let w = image.extent.width, h = image.extent.height
        guard w > 0, h > 0 else { return image }
        let scale = max(canvas.width / w, canvas.height / h)
        let tx = (canvas.width - w * scale) / 2, ty = (canvas.height - h * scale) / 2
        image = image.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
        return image.cropped(to: CGRect(origin: .zero, size: canvas))
    }

    /// The caption whose half-open [start, end) contains the exact frame time, positioned on the canvas.
    private func captionOverlay(_ instruction: EditDayInstruction, time: CMTime, canvas: CGSize) -> CIImage? {
        guard let span = instruction.captions.first(where: { $0.contains(time) }) else { return nil }
        let renderID = instruction.renderID
        guard let entry = OverlayRegistry.entry(for: renderID) else {
            // Unregistered (or not yet registered): drop anything cached for this render, cache nothing.
            state.withLock { $0.captions = $0.captions.filter { $0.key.renderID != renderID } }
            return nil
        }
        let key = CacheKey(renderID: renderID, generation: entry.generation, index: span.index,
                           width: Int(canvas.width.rounded()), height: Int(canvas.height.rounded()))
        if let cached = state.withLock({ $0.captions[key] }) { return cached }
        var overlay: CIImage?
        if let cg = entry.provider.captionImage(index: span.index, text: span.text, canvas: canvas) {
            overlay = Self.place(CIImage(cgImage: cg), canvas: canvas)
        }
        state.withLock { s in
            // Entries from an older registration of this render id are stale.
            s.captions = s.captions.filter { $0.key.renderID != renderID || $0.key.generation == entry.generation }
            s.captions[key] = .some(overlay)
        }
        return overlay
    }

    /// See `OverlayProvider` for the placement rule.
    static func place(_ image: CIImage, canvas: CGSize) -> CIImage {
        let size = image.extent.size
        if abs(size.width - canvas.width) < 1, abs(size.height - canvas.height) < 1 { return image }
        let centerFromTop = canvas.height * CaptionStyle.default.centerY
        let x = ((canvas.width - size.width) / 2).rounded()
        let y = (canvas.height - centerFromTop - size.height / 2).rounded()
        return image.transformed(by: CGAffineTransform(translationX: x, y: y))
    }
}
