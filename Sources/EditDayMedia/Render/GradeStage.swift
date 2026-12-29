import CoreGraphics
import CoreImage
import EditDayCore
import Foundation
import Synchronization

/// One grade ready to draw: its colour cube and what needs neighbouring pixels. Baking is the slow part (milliseconds),
/// so it happens when a grade changes, never per frame, and equal grades share one stage.
public struct GradeStage: Sendable {
    let cube: (data: Data, size: Int)?
    let sharpen: Double, denoise: Double, vignette: Double

    /// A grade, with the content of the LUTs that were there for it.
    private struct Key: Equatable { let adjust: ColorAdjust, luts: LUTSet }
    private static let recent = Mutex<[(Key, GradeStage)]>([])
    /// A cube with a LUT has 4 MB, one without half a megabyte.
    static let recentBytes = 96 << 20

    /// Nil for a grade that changes nothing. A LUT without a table in `luts` is left out.
    public static func make(_ adjust: ColorAdjust?, luts: LUTSet = [:]) -> GradeStage? {
        guard let adjust, !adjust.isIdentity else { return nil }
        let files = adjust.lutFiles, luts = files.isEmpty ? [:] : luts.filter { files.contains($0.key) }, key = Key(adjust: adjust, luts: luts)
        // Least recently used goes first: a long drag must not push out the other clips' grades.
        let known: GradeStage? = recent.withLock { all in
            guard let i = all.lastIndex(where: { $0.0 == key }) else { return nil }
            let hit = all.remove(at: i)
            all.append(hit)
            return hit.1
        }
        if let known { return known }
        let stage = GradeStage(adjust.clamped, luts)
        recent.withLock { all in
            all.append((key, stage))
            var bytes = 0
            let kept = all.reversed().prefix { bytes += $0.1.cube?.data.count ?? 0; return bytes <= recentBytes }.count
            all.removeFirst(all.count - min(96, max(1, kept)))
        }
        return stage
    }

    private init(_ a: ColorAdjust, _ luts: LUTSet) {
        cube = GradeMath.cube(a, luts: luts)
        func total(_ a: ColorAdjust, _ key: KeyPath<ColorAdjust, Double>) -> Double {
            min(1, a[keyPath: key] + (a.look.map { $0.amount * total($0.grade, key) } ?? 0))
        }
        sharpen = total(a, \.sharpen); denoise = total(a, \.denoise); vignette = total(a, \.vignette)
    }

    /// `unit` is the canvas's shorter side over 1080, so a small preview and the export look the same.
    func draw(_ image: CIImage, unit: Double) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return image }
        var out = image
        if denoise > 0 {
            out = out.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.06 * denoise, "inputSharpness": 0.4,
            ]).cropped(to: extent)
        }
        if let cube {
            out = out.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": cube.size, "inputCubeData": cube.data])
        }
        if sharpen > 0 {
            out = out.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(0.6, 2.4 * unit), kCIInputIntensityKey: 0.9 * sharpen,
            ]).cropped(to: extent)
        }
        if vignette > 0 {
            // A black layer that thickens towards the corners, kept inside the picture's own alpha.
            let center = CIVector(x: extent.midX, y: extent.midY), corner = hypot(extent.width, extent.height) / 2
            let shade = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: center, "inputRadius0": corner * 0.45, "inputRadius1": corner * 1.1,
                "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0.85 * vignette),
            ])?.outputImage?.cropped(to: extent)
            if let shade { out = shade.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: out]) }
        }
        return out.cropped(to: extent)
    }
}

/// The grades of a timeline: each clip's by id (a cut's or a cutaway's), and the whole video's.
public struct GradeSet: Sendable {
    var clips: [String: GradeStage] = [:]
    var video: GradeStage?
    /// Clips the video's grade is not drawn on. Here rather than in the layers, so a preview can change it while it plays.
    var withoutVideo: Set<String> = []

    public init() {}
    public init(_ timeline: RenderTimeline) {
        for s in timeline.segments {
            guard let id = s.cutID else { continue }
            if let stage = GradeStage.make(s.adjust, luts: timeline.luts) { clips[Self.key(cut: id)] = stage }
            if !s.takesVideoGrade { withoutVideo.insert(Self.key(cut: id)) }
        }
        for c in timeline.cutaways {
            if let stage = GradeStage.make(c.adjust, luts: timeline.luts) { clips[c.id] = stage }
            if !c.takesVideoGrade { withoutVideo.insert(c.id) }
        }
        video = GradeStage.make(timeline.grade, luts: timeline.luts)
    }

    /// Cut and cutaway ids are separate namespaces.
    static func key(cut id: String) -> String { "V1:" + id }
}

/// Grades of previews that are being regraded while they play, by render id. An instruction's own grades apply until
/// a set is put here; exports never have one. Setting it is all a drag costs: no composition is rebuilt.
public enum LiveGrades {
    private static let sets = Mutex<[UUID: GradeSet]>([:])
    public static func set(_ grades: GradeSet, for renderID: UUID) { sets.withLock { $0[renderID] = grades } }
    public static func remove(_ renderID: UUID) { sets.withLock { _ = $0.removeValue(forKey: renderID) } }
    static func current(_ renderID: UUID) -> GradeSet? { sets.withLock { $0[renderID] } }
}

/// Small copies of the frames a preview draws, without captions, for the scopes.
public enum FrameTap {
    /// 8-bit RGBA, `width` × `height`.
    public struct Frame: Sendable {
        public let rgba: [UInt8]
        public let width: Int, height: Int
        public init(rgba: [UInt8], width: Int, height: Int) { self.rgba = rgba; self.width = width; self.height = height }
    }
    private struct Tap: Sendable {
        let send: @Sendable (Frame) -> Void
        var last = ContinuousClock.now - .seconds(1)
        /// The newest frame that came too soon. It is sent when its turn comes, so the last frame of a scrub or a
        /// drag always arrives.
        var waiting: CIImage?
    }
    private static let taps = Mutex<[UUID: Tap]>([:])
    /// While playing, at most this often.
    static let interval = Duration.milliseconds(80)

    public static func set(for renderID: UUID, _ send: @escaping @Sendable (Frame) -> Void) { taps.withLock { $0[renderID] = Tap(send: send) } }
    public static func remove(_ renderID: UUID) { taps.withLock { _ = $0.removeValue(forKey: renderID) } }

    static func take(_ image: CIImage, renderID: UUID, canvas: CGSize) {
        let send: (@Sendable (Frame) -> Void)? = taps.withLock { all in
            guard var tap = all[renderID] else { return nil }
            defer { all[renderID] = tap }
            let since = tap.last.duration(to: .now)
            guard since < interval else {
                tap.last = .now
                tap.waiting = nil
                return tap.send
            }
            if tap.waiting == nil {
                let left = interval - since
                Task.detached(priority: .userInitiated) {
                    try? await Task.sleep(for: left)
                    sendWaiting(renderID: renderID, canvas: canvas)
                }
            }
            tap.waiting = image
            return nil
        }
        if let send { deliver(image, canvas: canvas, to: send) }
    }

    private static func sendWaiting(renderID: UUID, canvas: CGSize) {
        let due: (image: CIImage, send: @Sendable (Frame) -> Void)? = taps.withLock { all in
            guard let tap = all[renderID], let image = tap.waiting else { return nil }
            all[renderID]?.waiting = nil
            all[renderID]?.last = .now
            return (image, tap.send)
        }
        if let due { deliver(due.image, canvas: canvas, to: due.send) }
    }

    private static func deliver(_ image: CIImage, canvas: CGSize, to send: @Sendable (Frame) -> Void) {
        guard let frame = GradeRenderer.pixels(of: image, extent: CGRect(origin: .zero, size: canvas), width: 128) else { return }
        send(frame)
    }
}

/// Grades drawn on single images: looks shown on a still, contact sheets, photos.
public enum GradeRenderer {
    public static func image(_ image: CGImage, grades: [ColorAdjust?], luts: LUTSet = [:]) -> CGImage? {
        var out = CIImage(cgImage: image)
        let unit = Double(min(image.width, image.height)) / 1080
        for stage in grades.compactMap({ GradeStage.make($0, luts: luts) }) { out = stage.draw(out, unit: unit) }
        return EditDayCompositor.ciContext.createCGImage(out, from: out.extent)
    }

    public static func pixels(of image: CGImage, width: Int = 128) -> FrameTap.Frame? {
        let source = CIImage(cgImage: image)
        return pixels(of: source, extent: source.extent, width: width)
    }

    static func pixels(of image: CIImage, extent: CGRect, width: Int) -> FrameTap.Frame? {
        guard extent.width > 0, extent.height > 0 else { return nil }
        let width = min(width, Int(extent.width)), scale = Double(width) / extent.width
        let height = max(1, Int((extent.height * scale).rounded()))
        guard width > 0 else { return nil }
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: Double(height) / extent.height))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        EditDayCompositor.ciContext.render(small, toBitmap: &bytes, rowBytes: width * 4,
                                           bounds: CGRect(x: extent.minX * scale, y: extent.minY, width: Double(width), height: Double(height)),
                                           format: .RGBA8, colorSpace: nil)
        return FrameTap.Frame(rgba: bytes, width: width, height: height)
    }
}
