import Foundation

public enum ProcessLiveness {
    public static func isRunning(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}

/// What the user is looking at in the app: the open project, the playhead and the selection, as ids only.
/// The app rewrites it (`EditDayPaths.uiStateFile`) as they change; `eday here` joins it with the project on disk.
/// Disposable, and ignored once the app is no longer running.
public struct EditorUIState: Codable, Equatable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case picture, graphic, caption, audio }
        public var kind: Kind
        public var id: String
        public init(kind: Kind, id: String) { self.kind = kind; self.id = id }

        public init(_ target: PrecisionTarget) {
            switch target {
            case .picture(let id): self.init(kind: .picture, id: id)
            case .graphic(let id): self.init(kind: .graphic, id: id)
            case .caption(let id): self.init(kind: .caption, id: id)
            case .audio(let id): self.init(kind: .audio, id: id.uuidString)
            }
        }
    }

    /// A mark on a picture whose settings are open.
    public struct Mark: Codable, Equatable, Sendable {
        public var clip: String
        public var id: String
        public init(clip: String, id: String) { self.clip = clip; self.id = id }
    }

    public var pid: Int32
    /// Absolute path of the open project.
    public var project: String
    /// Playhead, timeline seconds.
    public var time: Double
    public var playing: Bool
    /// The selection, the primary item first.
    public var selected: [Item]
    public var mark: Mark?
    /// With the Colors panel open: what it grades, as `eday grade` names it.
    public var grading: [String]?
    /// Selected transcript words, inclusive.
    public var firstWord: Int?
    public var lastWord: Int?

    public init(pid: Int32 = ProcessInfo.processInfo.processIdentifier, project: String, time: Double, playing: Bool = false,
                selected: [Item] = [], mark: Mark? = nil, words: ClosedRange<Int>? = nil,
                grading: [String]? = nil) {
        self.grading = grading
        self.pid = pid; self.project = project; self.time = time; self.playing = playing
        self.selected = selected; self.mark = mark
        firstWord = words?.lowerBound; lastWord = words?.upperBound
    }

    /// Nil when no app is running with a project open.
    public static func load(paths: EditDayPaths) -> Self? {
        guard let data = try? Data(contentsOf: paths.uiStateFile),
              let state = try? JSONDecoder().decode(Self.self, from: data),
              ProcessLiveness.isRunning(state.pid) else { return nil }
        return state
    }

    public func save(paths: EditDayPaths) throws {
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: paths.uiStateFile, options: .atomic)
    }

    /// Removes the file if `pid` wrote it (another copy of the app may have taken over).
    public static func clear(paths: EditDayPaths, pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        guard load(paths: paths)?.pid == pid else { return }
        try? FileManager.default.removeItem(at: paths.uiStateFile)
    }
}
