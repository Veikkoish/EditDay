import Foundation

/// How a file is split for TikTok: `floor(size / chunkSize)` chunks, the remainder folded into the last one.
public struct TikTokChunkPlan: Codable, Sendable, Equatable {
    public static let preferredChunk: Int64 = 10_000_000

    public var size: Int64
    public var chunkSize: Int64
    public var count: Int

    public init(size: Int64) {
        self.size = size
        chunkSize = size >= Self.preferredChunk ? Self.preferredChunk : size
        count = size >= Self.preferredChunk ? Int(size / Self.preferredChunk) : 1
    }

    /// Byte range of chunk `index`, end exclusive.
    public func range(_ index: Int) -> Range<Int64> {
        let start = Int64(index) * chunkSize
        return start..<(index == count - 1 ? size : start + chunkSize)
    }

    /// The chunk to send next when TikTok already has `uploaded` bytes.
    public func chunk(containing uploaded: Int64) -> Int {
        guard chunkSize > 0 else { return 0 }
        return min(count - 1, max(0, Int(uploaded / chunkSize)))
    }
}
