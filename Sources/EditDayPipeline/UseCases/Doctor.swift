import EditDayCore
import EditDayServices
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

    public init(
        paths: EditDayPaths, secrets: Secrets,
        searchDirs: [String] = Doctor.defaultSearchDirs()
    ) {
        self.paths = paths
        self.secrets = secrets
        self.searchDirs = searchDirs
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
        for entry in secrets.presence() {
            let detail = entry.source.map { "set (\($0.rawValue))" } ?? "not set"
            checks.append(.init(name: entry.key, level: entry.source == nil ? .warn : .ok, detail: detail))
        }
        checks.append(diskCheck())
        checks.append(modelCheck())
        checks.append(skillCheck())
        checks.append(configCheck())
        return DoctorSummary(checks: checks)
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
        return models.isEmpty
            ? .init(name: "whisper model", level: .warn, detail: "none in \(paths.modelsDir.path) (needed from Phase 2)")
            : .init(name: "whisper model", level: .ok, detail: models.sorted().joined(separator: ", "))
    }

    private func skillCheck() -> DoctorSummary.Check {
        let skill = paths.userHome.appendingPathComponent(".claude/skills/editday/SKILL.md")
        return FileManager.default.fileExists(atPath: skill.path)
            ? .init(name: "editday skill", level: .ok, detail: skill.path)
            : .init(name: "editday skill", level: .warn, detail: "not installed at \(skill.path)")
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
