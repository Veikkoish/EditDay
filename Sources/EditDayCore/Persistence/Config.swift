import Foundation

/// `$EDITDAY_HOME/config.json`. Unknown keys are preserved in `extras`.
public struct Config: Codable, Sendable, Equatable {
    public static let defaultProjectsDir = "~/Movies/EditDay-Projects"
    public static let defaultScriptsDir = "~/Documents/EditDay/Scripts"
    public static let defaultSoundEffectsDir = "~/Movies/sfx"
    public static let defaultSpeechEngine = "whisper"
    public static let defaultScriptMatchThreshold = 0.35

    public var projectsDir: String
    public var scriptsDir: String
    public var footageDirs: [String]
    /// Spend limits by service name.
    public var budgets: [String: Double]
    /// Default speech engine id: `whisper`, `apple` or `openai`.
    public var speechEngine: String
    /// Language spoken in new projects (`SpeechLanguage.stored`). Nil = English.
    public var speechLanguage: String?
    /// The creator style meant by "my style" (`CreatorStyle.id`). Nil = the only one there is.
    public var defaultStyle: String?
    /// Folder of the user's sound effects. Nil = `defaultSoundEffectsDir`.
    public var soundEffectsDir: String?
    /// Minimum `ScriptMatcher` score to link a script.
    public var scriptMatchThreshold: Double
    public var extras: [String: JSONValue]

    public init(
        projectsDir: String = Config.defaultProjectsDir, scriptsDir: String = Config.defaultScriptsDir,
        footageDirs: [String] = [], budgets: [String: Double] = [:],
        speechEngine: String = Config.defaultSpeechEngine, scriptMatchThreshold: Double = Config.defaultScriptMatchThreshold,
        extras: [String: JSONValue] = [:]
    ) {
        self.projectsDir = projectsDir; self.scriptsDir = scriptsDir
        self.footageDirs = footageDirs; self.budgets = budgets
        self.speechEngine = speechEngine; self.scriptMatchThreshold = scriptMatchThreshold; self.extras = extras
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case projectsDir, scriptsDir, footageDirs, budgets, speechEngine, speechLanguage, scriptMatchThreshold, defaultStyle, soundEffectsDir
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projectsDir = try c.decodeIfPresent(String.self, forKey: .projectsDir) ?? Config.defaultProjectsDir
        scriptsDir = try c.decodeIfPresent(String.self, forKey: .scriptsDir) ?? Config.defaultScriptsDir
        footageDirs = try c.decodeIfPresent([String].self, forKey: .footageDirs) ?? []
        budgets = try c.decodeIfPresent([String: Double].self, forKey: .budgets) ?? [:]
        speechEngine = try c.decodeIfPresent(String.self, forKey: .speechEngine) ?? Config.defaultSpeechEngine
        speechLanguage = try c.decodeIfPresent(String.self, forKey: .speechLanguage)
        defaultStyle = try c.decodeIfPresent(String.self, forKey: .defaultStyle)
        soundEffectsDir = try c.decodeIfPresent(String.self, forKey: .soundEffectsDir)
        scriptMatchThreshold =
            try c.decodeIfPresent(Double.self, forKey: .scriptMatchThreshold) ?? Config.defaultScriptMatchThreshold
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectsDir, forKey: .projectsDir)
        try c.encode(scriptsDir, forKey: .scriptsDir)
        try c.encode(footageDirs, forKey: .footageDirs)
        try c.encode(budgets, forKey: .budgets)
        try c.encode(speechEngine, forKey: .speechEngine)
        try c.encodeIfPresent(speechLanguage, forKey: .speechLanguage)
        try c.encodeIfPresent(defaultStyle, forKey: .defaultStyle)
        try c.encodeIfPresent(soundEffectsDir, forKey: .soundEffectsDir)
        try c.encode(scriptMatchThreshold, forKey: .scriptMatchThreshold)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    /// Loads `paths.configFile`, or returns defaults if it doesn't exist.
    public static func load(paths: EditDayPaths) throws(StoreError) -> Config {
        try load(from: paths.configFile)
    }

    /// Loads `url`, or returns defaults if it doesn't exist.
    public static func load(from url: URL) throws(StoreError) -> Config {
        guard FileIO.exists(url) else { return Config() }
        let data = try FileIO.read(url)
        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch {
            throw .decode(path: url.path, message: ReadableDecoding.message(error))
        }
    }

    public func save(paths: EditDayPaths) throws(StoreError) {
        try save(to: paths.configFile)
    }

    public func save(to url: URL) throws(StoreError) {
        try FileIO.writeAtomically(try ProjectCoding.encodeCanonical(self), to: url)
    }

    public func projectsURL(paths: EditDayPaths) -> URL { paths.expand(projectsDir) }
    public func scriptsURL(paths: EditDayPaths) -> URL { paths.expand(scriptsDir) }
    public func soundEffectsURL(paths: EditDayPaths) -> URL { paths.expand(soundEffectsDir ?? Self.defaultSoundEffectsDir) }
    public func footageURLs(paths: EditDayPaths) -> [URL] { footageDirs.map(paths.expand) }
}
