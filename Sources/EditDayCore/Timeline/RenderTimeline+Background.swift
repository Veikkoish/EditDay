import Foundation

public extension RenderTimeline {
    /// The layer behind the cut-out person (layout cutout only).
    struct Background: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case image, video, motion }
        public var kind: Kind
        /// Project-relative; for motion, the resolved `assets/motion/<hash>.mov`.
        public var asset: String
        public var crop: NormalizedRect?
        /// Video/motion true, image false.
        public var loops: Bool

        public init(kind: Kind, asset: String, crop: NormalizedRect? = nil, loops: Bool) {
            self.kind = kind; self.asset = asset; self.crop = crop; self.loops = loops
        }
    }
}
