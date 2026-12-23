import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Vision

public enum VisionError: Error, Equatable, Sendable {
    case unreadable(path: String, message: String)
    case failed(message: String)
}

/// OCRs burned-in captions of a reference edit into `[CaptionCard]` (times on the video's clock).
public struct ReferenceCaptionOCR: Sendable {
    public var minConfidence: Float
    /// Minimum text box height as a fraction of the cropped band height.
    public var minBoxHeight: Double
    public var maxConcurrency: Int

    public init(minConfidence: Float = 0.4, minBoxHeight: Double = 0.06, maxConcurrency: Int = 4) {
        self.minConfidence = minConfidence; self.minBoxHeight = minBoxHeight; self.maxConcurrency = max(1, maxConcurrency)
    }

    /// `band` is the fraction of frame height from the top.
    public func extract(video: URL, fps: Double = 10, band: ClosedRange<Double> = 0.55...0.85) async throws(VisionError) -> [CaptionCard] {
        let frames = try await ocrFrames(video: video, fps: fps, band: band)
        return CardCollapse.collapse(frames: frames, dt: 1 / fps)
    }

    /// Per-frame band text, sorted by time.
    public func ocrFrames(video: URL, fps: Double, band: ClosedRange<Double>) async throws(VisionError) -> [OCRFrame] {
        let duration: Double
        do {
            duration = try await AVURLAsset(url: video).load(.duration).seconds
        } catch {
            throw .unreadable(path: video.path, message: error.localizedDescription)
        }
        guard duration.isFinite, duration > 0, fps > 0 else { throw .failed(message: "bad duration or fps") }
        let count = Int((duration * fps).rounded(.down))
        let stripes = min(maxConcurrency, max(1, count))
        let minConf = minConfidence, minH = minBoxHeight
        let result: (frames: [OCRFrame], decoded: Int) = await withTaskGroup(of: (frames: [OCRFrame], decoded: Int).self) { group in
            for s in 0..<stripes {
                group.addTask {
                    await Self.processStripe(video: video, fps: fps, band: band, indices: Array(stride(from: s, to: count, by: stripes)),
                                       minConfidence: minConf, minBoxHeight: minH)
                }
            }
            var all: [OCRFrame] = []
            var decoded = 0
            for await part in group { all += part.frames; decoded += part.decoded }
            return (all, decoded)
        }
        if Task.isCancelled { throw .failed(message: "cancelled") }
        if result.decoded == 0 && count > 0 { throw .failed(message: "no frames could be decoded") }
        return result.frames.sorted { $0.time < $1.time }
    }

    private static func processStripe(video: URL, fps: Double, band: ClosedRange<Double>, indices: [Int],
                                      minConfidence: Float, minBoxHeight: Double) async -> (frames: [OCRFrame], decoded: Int) {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 540, height: 960)
        var out: [OCRFrame] = []
        var decoded = 0
        for i in indices {
            if Task.isCancelled { break }
            let t = Double(i) / fps
            let time = CMTime(seconds: t, preferredTimescale: 600)
            // An undecodable frame stays in the sequence as empty text so CardCollapse can bridge it.
            let text: String
            if let image = try? await gen.image(at: time).image {
                decoded += 1
                text = await BlockingIO.run {
                    recognize(image, band: band, minConfidence: minConfidence, minBoxHeight: minBoxHeight)
                }
            } else {
                text = ""
            }
            out.append(OCRFrame(time: t, text: text))
        }
        return (out, decoded)
    }

    static func recognize(_ image: CGImage, band: ClosedRange<Double>, minConfidence: Float, minBoxHeight: Double) -> String {
        let h = Double(image.height), w = Double(image.width)
        let rect = CGRect(x: 0, y: (h * band.lowerBound).rounded(), width: w, height: (h * (band.upperBound - band.lowerBound)).rounded())
        guard let crop = image.cropping(to: rect) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        let handler = VNImageRequestHandler(cgImage: crop, options: [:])
        guard (try? handler.perform([request])) != nil else { return "" }
        var lines: [(y: Double, x: Double, text: String)] = []
        for obs in request.results ?? [] {
            guard let cand = obs.topCandidates(1).first, cand.confidence >= minConfidence,
                  Double(obs.boundingBox.height) >= minBoxHeight else { continue }
            lines.append((Double(obs.boundingBox.midY), Double(obs.boundingBox.minX), cand.string))
        }
        // Top to bottom (Vision's origin is bottom-left), then left to right; group lines on the same row.
        lines.sort { abs($0.y - $1.y) > 0.05 ? $0.y > $1.y : $0.x < $1.x }
        return lines.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
