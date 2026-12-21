import Foundation

/// One stretch of local footage that matches a query. Times are seconds in the file at `path`.
public struct BrollHit: Codable, Sendable, Equatable {
    public var path: String
    public var start: Double
    public var end: Double
    public var score: Double

    public init(path: String, start: Double, end: Double, score: Double) {
        self.path = path; self.start = start; self.end = end; self.score = score
    }
}

/// Searches local footage. Implemented by the footage index; `eday cutaways suggest` depends only on this.
public protocol FootageSearching: Sendable {
    func search(_ query: String, limit: Int) async throws(PipelineError) -> [BrollHit]
}
