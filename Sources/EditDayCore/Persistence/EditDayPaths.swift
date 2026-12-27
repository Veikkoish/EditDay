import Foundation

/// Runtime home locations. `home` = `$EDITDAY_HOME` if set, else `~/.editday`.
public struct EditDayPaths: Sendable, Equatable {
    public let home: URL
    /// The user's home directory (for `~` expansion).
    public let userHome: URL

    public init(home: URL, userHome: URL) {
        self.home = home
        self.userHome = userHome
    }

    /// Resolves from an environment dictionary (inject one in tests).
    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let userHomePath = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let userHome = URL(fileURLWithPath: userHomePath, isDirectory: true)
        self.userHome = userHome
        if let custom = environment["EDITDAY_HOME"], !custom.isEmpty {
            self.home = Self.expand(custom, userHome: userHome)
        } else {
            self.home = userHome.appendingPathComponent(".editday", isDirectory: true)
        }
    }

    public var configFile: URL { home.appendingPathComponent("config.json") }
    public var activeFile: URL { home.appendingPathComponent("active.json") }
    /// What the running app shows: see `EditorUIState`.
    public var uiStateFile: URL { home.appendingPathComponent("ui-state.json") }
    public var usageFile: URL { home.appendingPathComponent("usage.jsonl") }
    /// What EditDay should learn: see `TodoList`.
    public var todoFile: URL { home.appendingPathComponent("todo.md") }
    public var vocabFile: URL { home.appendingPathComponent("vocab.txt") }
    public var modelsDir: URL { home.appendingPathComponent("models", isDirectory: true) }
    public var cacheDir: URL { home.appendingPathComponent("cache", isDirectory: true) }
    public var secretsDir: URL { home.appendingPathComponent("secrets", isDirectory: true) }
    public var youtubeTokenFile: URL { secretsDir.appendingPathComponent("youtube-token.json") }
    public var youtubeSessionsDir: URL { secretsDir.appendingPathComponent("youtube-sessions", isDirectory: true) }

    /// Expands a leading `~` against `userHome`; relative paths resolve against the current directory.
    public func expand(_ path: String) -> URL {
        Self.expand(path, userHome: userHome)
    }

    static func expand(_ path: String, userHome: URL) -> URL {
        if path == "~" { return userHome }
        if path.hasPrefix("~/") {
            return userHome.appendingPathComponent(String(path.dropFirst(2)))
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}
