import AVFoundation
import CoreImage
import Synchronization
import VideoToolbox

/// The colours a track was recorded in, when they are not Rec.709 (HDR, Display P3, …).
///
/// AVFoundation converts frames for a custom compositor only when a track's label differs from the video composition's, and then skips
/// the first frame of every export or playback and every frame of an `AVAssetImageGenerator` (seen up to macOS 26). So the
/// composition's tracks are all labelled 709, in the file and in the stream (`BitstreamColor`), which makes every frame
/// arrive as recorded, and `Rec709Converter` converts them with the same engine and result. Everything is composited in 709. ADR 0032.
struct RecordedColor: Sendable, Equatable {
    var primaries: String
    var transfer: String
    var matrix: String

    /// Labels the video tracks of `composition` 709 and returns the real colours of those that are not. Call it after the last insert.
    static func relabel(_ composition: AVMutableComposition) -> [CMPersistentTrackID: RecordedColor] {
        var out: [CMPersistentTrackID: RecordedColor] = [:]
        for track in composition.tracks(withMediaType: .video) {
            for case let format as CMFormatDescription in track.formatDescriptions {
                guard let color = RecordedColor(format), let plain = color.labelled709(format) else { continue }
                out[track.trackID] = color
                track.replaceFormatDescription(format, with: plain)
            }
        }
        return out
    }

    /// Nil for footage that is 709 or does not say what it is.
    init?(_ format: CMFormatDescription) {
        func tag(_ key: CFString) -> String? { CMFormatDescriptionGetExtension(format, extensionKey: key) as? String }
        let plain = (kCVImageBufferColorPrimaries_ITU_R_709_2 as String, kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                     kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        primaries = tag(kCMFormatDescriptionExtension_ColorPrimaries) ?? plain.0
        transfer = tag(kCMFormatDescriptionExtension_TransferFunction) ?? plain.1
        matrix = tag(kCMFormatDescriptionExtension_YCbCrMatrix) ?? plain.2
        if primaries == plain.0, transfer == plain.1 { return nil }
    }

    /// The same format in 709. Its matrix stays: frames are decoded to RGB with it.
    func labelled709(_ format: CMFormatDescription) -> CMFormatDescription? {
        var extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
        extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String] = nil
        extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] = nil
        // Phones record Dolby Vision on top of HLG. Left in, macOS applies it from the second frame on.
        let key = kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String
        if var atoms = extensions[key] as? [String: Any] {
            for name in ["dvcC", "dvvC", "dvwC", "amve"] { atoms[name] = nil }
            if let atom = atoms["hvcC"] as? Data, let plain = BitstreamColor.labelled709(hvcC: atom, code: BitstreamColor.code(self)) {
                atoms["hvcC"] = plain
            }
            extensions[key] = atoms
        }
        extensions[kCMFormatDescriptionExtension_VerbatimSampleDescription as String] = nil
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var out: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(format), width: size.width,
                                       height: size.height, extensions: extensions as CFDictionary, formatDescriptionOut: &out)
        return out
    }
}

extension EditDayCompositor {
    /// The frame of `trackID` in 709 with square pixels. Mattes are read as they are instead: their values are not colours.
    func picture(_ trackID: CMPersistentTrackID, _ request: AVAsynchronousVideoCompositionRequest) -> CIImage? {
        guard let buffer = request.sourceReadOnlyPixelBuffer(byTrackID: trackID) else { return nil }
        guard let color = (request.videoCompositionInstruction as? EditDayInstruction)?.colors[trackID] else {
            return buffer.withUnsafeBuffer { Self.squared(CIImage(cvPixelBuffer: $0), $0) }
        }
        let image = converter.image(buffer, recordedIn: color)
        return buffer.withUnsafeBuffer { Self.squared(image, $0) }
    }

    /// Some cameras (AVCHD, HDV) store 1920 pixels as 1440 wide ones. The height is kept, as a track's `naturalSize` does.
    private static func squared(_ image: CIImage, _ buffer: CVPixelBuffer) -> CIImage {
        guard let aspect = CVBufferCopyAttachment(buffer, kCVImageBufferPixelAspectRatioKey, nil) as? [CFString: Any],
              let h = (aspect[kCVImageBufferPixelAspectRatioHorizontalSpacingKey] as? NSNumber)?.doubleValue,
              let v = (aspect[kCVImageBufferPixelAspectRatioVerticalSpacingKey] as? NSNumber)?.doubleValue,
              h > 0, v > 0, h != v else { return image }
        return image.transformed(by: CGAffineTransform(scaleX: h / v, y: 1))
    }
}

final class Rec709Converter: Sendable {
    private struct State {
        var session: VTPixelTransferSession?
        /// One per frame size: recordings of different sizes can be on screen together. The last few sizes are kept.
        var pools: [(pool: CVPixelBufferPool, width: Int, height: Int)] = []
    }

    private let state = Mutex(State())

    /// A frame that cannot be converted comes back as it is.
    func image(_ buffer: CVReadOnlyPixelBuffer, recordedIn color: RecordedColor) -> CIImage {
        state.withLock { state in
            buffer.withUnsafeBuffer { source in CIImage(cvPixelBuffer: Self.converted(source, color, &state) ?? source) }
        }
    }

    private static func converted(_ source: CVPixelBuffer, _ color: RecordedColor, _ state: inout State) -> CVPixelBuffer? {
        if state.session == nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &state.session)
            if let session = state.session {
                for (key, value) in [
                    (kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
                    (kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
                    (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
                ] { VTSessionSetProperty(session, key: key, value: value) }
            }
        }
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        var pool = state.pools.first { $0.width == width && $0.height == height }?.pool
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true,
            ] as CFDictionary, &pool)
            if let pool { state.pools = state.pools.suffix(3) + [(pool, width, height)] }
        }
        guard let session = state.session, let pool else { return nil }
        var target: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target)
        guard let target else { return nil }
        // The frame's real colours, for the session to read. Nothing else looks at them (`EditDayCompositor.ciContext` ignores tags).
        CVBufferRemoveAttachment(source, kCVImageBufferCGColorSpaceKey)  // it would win over the tags
        CVBufferSetAttachments(source, [
            kCVImageBufferColorPrimariesKey: color.primaries, kCVImageBufferTransferFunctionKey: color.transfer,
            kCVImageBufferYCbCrMatrixKey: color.matrix,
        ] as CFDictionary, .shouldPropagate)
        return VTPixelTransferSessionTransferImage(session, from: source, to: target) == noErr ? target : nil
    }
}
