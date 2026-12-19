import Foundation

/// Per-project editor preferences, separate from the versioned project.json contract.
public struct EditorTrackState: Codable, Equatable, Sendable {
    public var addedVideoTracks = 0
    public var locked: Set<Int> = []
    public var hidden: Set<Int> = []
    public var muted: Set<Int> = []

    enum CodingKeys: String, CodingKey { case addedVideoTracks, locked, hidden, muted }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedVideoTracks = try c.decodeIfPresent(Int.self, forKey: .addedVideoTracks) ?? 0
        locked = try c.decodeIfPresent(Set<Int>.self, forKey: .locked) ?? []
        hidden = try c.decodeIfPresent(Set<Int>.self, forKey: .hidden) ?? []
        muted = try c.decodeIfPresent(Set<Int>.self, forKey: .muted) ?? []
    }
    /// Only preferences that change picture/sound participate in render freshness.
    public var renderSignature: String {
        guard !hidden.isEmpty || !muted.isEmpty else { return "" }
        return "h:" + hidden.sorted().map(String.init).joined(separator: ",")
            + ";m:" + muted.sorted().map(String.init).joined(separator: ",")
    }
    public init() {}

    public static func load(directory: URL) -> Self {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("derived/editor-tracks.json")),
              var state = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        state.addedVideoTracks = min(Cutaway.maxVideoTracks, max(0, state.addedVideoTracks))
        return state
    }

    public enum Failure: Error { case write(String) }
    public func save(directory: URL) throws(Failure) {
        do {
            let url = directory.appendingPathComponent("derived/editor-tracks.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        } catch { throw .write(error.localizedDescription) }
    }

    public mutating func removeLastEmptyTrack(occupied: Set<Int>) -> Bool {
        guard addedVideoTracks > 0, !occupied.contains(-addedVideoTracks) else { return false }
        locked.remove(-addedVideoTracks)
        hidden.remove(-addedVideoTracks)
        muted.remove(-addedVideoTracks)
        addedVideoTracks -= 1
        return true
    }
}
