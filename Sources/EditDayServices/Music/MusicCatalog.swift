import EditDayCore
import Foundation

/// An audio file found in the user's music folder. Metadata only: the original file is never copied or changed.
public struct CatalogTrack: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var genres: [String]
    public var duration: Double
    /// File URL used for previews and when the track is added to the timeline.
    public var url: URL
    public var pageURL: URL?
    /// Short license label, e.g. "CC BY 4.0", "CC0".
    public var license: String
    /// Credit line to put in publishing descriptions. Empty when the license needs none.
    public var credit: String
    public var source: String
    public var fileExtension: String
}

public struct CatalogPage: Sendable, Equatable {
    public var tracks: [CatalogTrack]
    public var nextPage: Int?
    public var notes: [String]

    public init(tracks: [CatalogTrack], nextPage: Int?, notes: [String] = []) {
        self.tracks = tracks; self.nextPage = nextPage; self.notes = notes
    }
}
