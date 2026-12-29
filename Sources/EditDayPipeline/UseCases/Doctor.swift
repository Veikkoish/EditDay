import CryptoKit
import EditDayCore
import EditDayGraphics
import EditDayServices
import EditDaySpeech
import Foundation

public struct DoctorSummary: Codable, Sendable, Equatable {
    public enum Level: String, Codable, Sendable { case ok, warn, fail }

    public struct Check: Codable, Sendable, Equatable {
        public var name: String
        public var level: Level
        public var detail: String
    }

    public var checks: [Check]
    public var level: Level { checks.contains { $0.level == .fail } ? .fail : (checks.contains { $0.level == .warn } ? .warn : .ok) }

    enum CodingKeys: String, CodingKey { case checks, overall }
    public init(checks: [Check]) { self.checks = checks }
    public init(from decoder: any Decoder) throws {
        checks = try decoder.container(keyedBy: CodingKeys.self).decode([Check].self, forKey: .checks)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(checks, forKey: .checks)
        try c.encode(level, forKey: .overall)
    }

    public var humanLines: [String] {
        checks.map { "[\($0.level.rawValue)] \($0.name): \($0.detail)" }
    }
}

public struct Doctor: Sendable {
    public var paths: EditDayPaths
    public var secrets: Secrets
    public var searchDirs: [String]
    /// Directory holding Claude Code skills (`$CLAUDE_SKILLS_DIR`, else `~/.claude/skills`).
    public var skillsDir: URL
    private let environment: [String: String]

    /// SHA-256 of `integrations/claude-code/skills/editday/SKILL.md`. A test keeps it in sync with the file.
    public static let skillHash = "4f54f585f6d234d93a62869d83818c3a56542090f7160d37c8e3a81ac8cfc830"

    public init(
        paths: EditDayPaths, secrets: Secrets,
        searchDirs: [String] = Doctor.defaultSearchDirs(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.paths = paths
        self.secrets = secrets
        self.searchDirs = searchDirs
        self.environment = environment
        if let custom = environment["CLAUDE_SKILLS_DIR"], !custom.isEmpty {
            self.skillsDir = paths.expand(custom)
        } else {
            self.skillsDir = paths.userHome.appendingPathComponent(".claude/skills", isDirectory: true)
        }
    }

    /// Production wiring: secrets resolved from the process environment.
    public static func live(paths: EditDayPaths) -> Doctor {
        Doctor(paths: paths, secrets: Secrets())
    }

    public static func defaultSearchDirs(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let pathDirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return pathDirs + ["/opt/homebrew/bin", "/usr/local/bin"]
    }

    public func findTool(_ name: String) -> String? {
        for dir in searchDirs {
            let p = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public func run() -> DoctorSummary {
        var checks: [DoctorSummary.Check] = []
        for (tool, required) in [("ffmpeg", true), ("ffprobe", true), ("whisper-cli", false), ("xcodegen", false)] {
            if let p = findTool(tool) {
                checks.append(.init(name: tool, level: .ok, detail: p))
            } else {
                checks.append(.init(name: tool, level: required ? .fail : .warn, detail: "not found"))
            }
        }
        for entry in secrets.presence() where entry.key != GoogleClientConfig.envKey && !PublishKeys.all.contains(entry.key) {
            let detail = entry.source.map { "set (\($0.rawValue))" } ?? "not set"
            checks.append(.init(name: entry.key, level: entry.source == nil ? .warn : .ok, detail: detail))
        }
        checks += youtubeChecks()
        checks += socialChecks()
        checks.append(diskCheck())
        checks.append(modelCheck())
        checks.append(blenderCheck())
        checks.append(skillCheck())
        checks.append(configCheck())
        return DoctorSummary(checks: checks)
    }

    /// Presence only, from local files; no network.
    private func youtubeChecks() -> [DoctorSummary.Check] {
        let name = "YouTube client secret"
        let client: DoctorSummary.Check = switch GoogleClientConfig.locate(paths: paths, secrets: secrets).0 {
        case .found: .init(name: name, level: .ok, detail: "found")
        case .missing: .init(name: name, level: .warn, detail: "missing (Desktop app client_secret*.json in \(paths.secretsDir.path))")
        case .ambiguous: .init(name: name, level: .warn, detail: "ambiguous (keep one or set \(GoogleClientConfig.envKey))")
        }
        let account: DoctorSummary.Check = TokenStore(paths: paths).load().map {
            .init(name: "YouTube", level: .ok, detail: "connected as \($0.channelTitle ?? "unknown channel")")
        } ?? .init(name: "YouTube", level: .warn, detail: "not connected")
        return [client, account]
    }

    /// Presence only, from local files; no network. Missing optional keys are not listed.
    private func socialChecks() -> [DoctorSummary.Check] {
        let keys = PublishKeys(paths: paths, secrets: secrets)
        var checks: [DoctorSummary.Check] = []
        for key in PublishKeys.all {
            if let source = keys.source(for: key) {
                checks.append(.init(name: key, level: .ok, detail: "set (\(source))"))
            } else if PublishKeys.required.contains(key) {
                checks.append(.init(name: key, level: .warn, detail: "not set"))
            }
        }
        if let token = InstagramToken.store(paths: paths).load() {
            let days = token.daysLeft()
            if days < 0 {
                checks.append(.init(name: "Instagram", level: .warn, detail: "sign-in expired; reconnect"))
            } else if let account = token.selected {
                checks.append(.init(name: "Instagram", level: days < 7 ? .warn : .ok,
                                    detail: "connected as @\(account.username) (\(days) days left\(days < 7 ? ", reconnect soon" : ""))"))
            } else {
                checks.append(.init(name: "Instagram", level: .warn, detail: "connected, no account selected (\(days) days left)"))
            }
        } else {
            checks.append(.init(name: "Instagram", level: .warn, detail: "not connected"))
        }
        checks.append(TikTokToken.store(paths: paths).load().map {
            .init(name: "TikTok", level: .ok, detail: "connected as \($0.displayName.isEmpty ? "unknown account" : $0.displayName)")
        } ?? .init(name: "TikTok", level: .warn, detail: "not connected"))
        return checks
    }

    private func diskCheck() -> DoctorSummary.Check {
        let values = try? paths.userHome.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values?.volumeAvailableCapacityForImportantUsage else {
            return .init(name: "disk", level: .warn, detail: "free space unknown")
        }
        let gb = Double(bytes) / 1_000_000_000
        return .init(name: "disk", level: gb < 8 ? .warn : .ok, detail: String(format: "%.1f GB free", gb))
    }

    private func modelCheck() -> DoctorSummary.Check {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: paths.modelsDir.path)) ?? []
        let models = items.filter { !$0.hasPrefix(".") }
        guard !models.isEmpty else { return .init(name: "whisper model", level: .warn, detail: "none in \(paths.modelsDir.path) (needed from Phase 2)") }
        let only = WhisperModel.languages(at: paths.whisperModel) == [.english] ? " (English only)" : ""
        return .init(name: "whisper model", level: .ok, detail: models.sorted().joined(separator: ", ") + only)
    }

    /// Optional: only Blender shots need it.
    private func blenderCheck() -> DoctorSummary.Check {
        let blender = BlenderRenderer(environment: environment)
        guard let file = blender.executable, let version = blender.version else {
            return .init(name: "Blender", level: .warn, detail: "not installed (only needed for eday blender)")
        }
        let old = version.compare("5.0", options: .numeric) == .orderedAscending
        return .init(name: "Blender", level: old ? .warn : .ok, detail: "\(version) at \(file.path)" + (old ? "; 5.0 or newer is needed" : ""))
    }

    private func skillCheck() -> DoctorSummary.Check {
        let skill = skillsDir.appendingPathComponent("editday/SKILL.md")
        let name = "editday skill"
        guard FileManager.default.fileExists(atPath: skill.path) else {
            return .init(name: name, level: .warn, detail: "missing at \(skill.path); run scripts/install-claude-skill.sh from the EditDay repo")
        }
        guard let data = try? Data(contentsOf: skill) else {
            return .init(name: name, level: .warn, detail: "unreadable at \(skill.path)")
        }
        return Self.contentHash(data) == Self.skillHash
            ? .init(name: name, level: .ok, detail: "installed at \(skill.path)")
            : .init(name: name, level: .warn, detail: "outdated at \(skill.path); run scripts/install-claude-skill.sh from the EditDay repo")
    }

    static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func configCheck() -> DoctorSummary.Check {
        do {
            let config = try Config.load(paths: paths)
            let active = try ActiveProject.load(paths: paths)?.path ?? "none"
            return .init(
                name: "config", level: .ok,
                detail: "\(paths.configFile.path); projects \(config.projectsURL(paths: paths).path); active \(active)")
        } catch {
            return .init(name: "config", level: .warn, detail: PipelineError.store(error).message)
        }
    }
}
