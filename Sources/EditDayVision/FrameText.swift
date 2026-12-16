import CoreGraphics
import Foundation
import Vision

/// Fast OCR of a whole frame into a small bag of search words.
public enum FrameText {
    /// Text whose vertical center lies in `excluding` (fractions of the frame height from the top, e.g. a burned-in
    /// caption band) is left out.
    public static func words(_ image: CGImage, maxWords: Int = 40, excluding: ClosedRange<Double>? = nil) async -> [String] {
        await BlockingIO.run {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            guard (try? handler.perform([request])) != nil else { return [] }
            // Vision's origin is bottom-left.
            let kept = (request.results ?? []).filter { !(excluding?.contains(1 - Double($0.boundingBox.midY)) ?? false) }
            let lines = kept.compactMap { $0.topCandidates(1).first }
                .filter { $0.confidence >= 0.3 }.map(\.string)
            return tokens(lines.joined(separator: " "), maxWords: maxWords)
        }
    }

    /// Lowercased, diacritic-free alphanumeric tokens of 2+ characters, first occurrence order, deduplicated.
    public static func tokens(_ text: String, maxWords: Int = 40) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        var seen = Set<String>(), out: [String] = []
        for part in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where part.count >= 2 {
            let w = String(part)
            if seen.insert(w).inserted {
                out.append(w)
                if out.count == maxWords { break }
            }
        }
        return out
    }
}
