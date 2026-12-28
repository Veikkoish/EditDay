import Foundation

/// How many pixels an exported file has. The project keeps its own size.
public enum ExportSize: String, Codable, CaseIterable, Sendable {
    /// The project's: 1080 on the shorter side.
    case standard = "hd"
    /// Twice that: 2160×3840 for 9:16.
    case uhd = "4k"

    public var factor: Int { self == .uhd ? 2 : 1 }

    /// More pixels than any preview or usual export: photos are decoded larger, and dropped once off screen.
    public static func isLarge(_ canvas: CGSize) -> Bool { canvas.width * canvas.height > 1.5 * 1920 * 1080 }

    /// Nil when the project is that large already.
    public func pixels(_ format: Format) -> PixelSize? {
        let size = PixelSize(width: format.width * factor, height: format.height * factor)
        return self == .standard || max(size.width, size.height) <= 4096 ? size : nil
    }
}

/// What the recordings on V1 have to give to a 4K file.
public struct FootageDetail: Sendable, Equatable {
    /// Clips that fill 4K with pixels of their own, those with more than the usual size shows, and those with nothing more.
    public var full = 0, some = 0, none = 0

    public init() {}

    /// Worth it for the footage itself; captions and graphics are always sharper.
    public var gains: Bool { full + some > 0 }

    /// What 4K does for this video.
    public var sentence: String {
        let all = full + some + none
        if all == 0 { return "Captions, graphics and detailed photos get sharper." }
        if !gains { return "The main footage has no more detail than the usual size shows. Captions, graphics and detailed photos get sharper." }
        if full == all { return "The main footage has enough detail for all of it." }
        return "\(full + some) of \(counted(all, "clip")) \(full + some == 1 ? "gets" : "get") sharper; footage that is smaller is enlarged."
    }
}

public extension RenderTimeline {
    func footageDetail(_ sources: [Source]) -> FootageDetail {
        let files = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = FootageDetail()
        for clip in segments where clip.hidden != true {
            guard let size = files[clip.sourceId]?.display, size.width > 0, size.height > 0 else { continue }
            // How much the picture is enlarged at the project's own size: at a half or less there is a pixel for each of 4K's.
            let picture = (width: Double(size.width), height: Double(size.height)), frame = (width: Double(width), height: Double(height))
            let turn = clip.orientation ?? ClipOrientation()
            let enlarged = (clip.fits ? turn.contain(picture: picture, frame: frame) : turn.cover(picture: picture, frame: frame)).scale * (clip.punchIn?.scale ?? 1)
            if enlarged <= 0.51 { out.full += 1 } else if enlarged < 0.95 { out.some += 1 } else { out.none += 1 }
        }
        return out
    }
}
