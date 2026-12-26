import Foundation

/// Per-project editor preferences, separate from the versioned project.json contract.
public struct EditorTrackState: Codable, Equatable, Sendable {
    public var addedVideoTracks = 0
    public var locked: Set<Int> = []
    public var hidden: Set<Int> = []
    public var muted: Set<Int> = []
    /// Graphics rows the user deleted. A row comes back when something is placed on it.
    public var closedGraphics: Set<Int> = []
    /// The user stopped the cutout: the editor makes it again only when asked to. An export still makes what it needs.
    public var cutoutPaused = false

    /// The V1 row and the caption row are switched off.
    public var pictureHidden = false
    public var captionsHidden = false

    enum CodingKeys: String, CodingKey { case pictureHidden, captionsHidden, addedVideoTracks, locked, hidden, muted, closedGraphics, cutoutPaused }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedVideoTracks = try c.decodeIfPresent(Int.self, forKey: .addedVideoTracks) ?? 0
        locked = try c.decodeIfPresent(Set<Int>.self, forKey: .locked) ?? []
        hidden = try c.decodeIfPresent(Set<Int>.self, forKey: .hidden) ?? []
        muted = try c.decodeIfPresent(Set<Int>.self, forKey: .muted) ?? []
        closedGraphics = try c.decodeIfPresent(Set<Int>.self, forKey: .closedGraphics) ?? []
        cutoutPaused = try c.decodeIfPresent(Bool.self, forKey: .cutoutPaused) ?? false
        pictureHidden = try c.decodeIfPresent(Bool.self, forKey: .pictureHidden) ?? false
        captionsHidden = try c.decodeIfPresent(Bool.self, forKey: .captionsHidden) ?? false
    }
    /// Only preferences that change picture/sound participate in render freshness.
    public var renderSignature: String {
        let rows = (pictureHidden ? ";v" : "") + (captionsHidden ? ";c" : "")
        guard !hidden.isEmpty || !muted.isEmpty else { return rows }
        return "h:" + hidden.sorted().map(String.init).joined(separator: ",")
            + ";m:" + muted.sorted().map(String.init).joined(separator: ",") + rows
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

    /// Forgets a deleted lane. Video tracks above it move down one, keeping their own settings.
    public mutating func removeTrack(_ lane: Int) {
        func without(_ lanes: Set<Int>) -> Set<Int> {
            Set(lanes.compactMap { $0 == lane ? nil : lane < 0 && $0 < lane ? $0 + 1 : $0 })
        }
        locked = without(locked); hidden = without(hidden); muted = without(muted)
        if lane >= 0 { closedGraphics.insert(lane) } else if -lane <= addedVideoTracks { addedVideoTracks -= 1 }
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
