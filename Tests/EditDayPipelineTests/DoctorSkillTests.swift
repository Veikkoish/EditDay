import EditDayCore
import EditDayServices
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct DoctorSkillTests {
    static let source = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("integrations/claude-code/skills/editday/SKILL.md")

    @Test func hashMatchesSkillSource() throws {
        let hash = Doctor.contentHash(try Data(contentsOf: Self.source))
        #expect(hash == Doctor.skillHash, "SKILL.md changed: set Doctor.skillHash = \"\(hash)\"")
    }

    @Test func missingInstalledOutdated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("editday-skill-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let paths = EditDayPaths(environment: ["HOME": root.path, "EDITDAY_HOME": root.appendingPathComponent(".editday").path])
        func check(_ env: [String: String]) -> DoctorSummary.Check? {
            Doctor(paths: paths, secrets: Secrets(environment: [:], paths: paths), searchDirs: [], environment: env)
                .run().checks.first { $0.name == "editday skill" }
        }
        let custom = root.appendingPathComponent("custom-skills", isDirectory: true)
        let env = ["CLAUDE_SKILLS_DIR": custom.path]

        let missing = try #require(check(env))
        #expect(missing.level == .warn && missing.detail.hasPrefix("missing at \(custom.path)"))
        #expect(missing.detail.hasSuffix("from the EditDay repo"))

        let dir = custom.appendingPathComponent("editday", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent("SKILL.md")
        try Data(contentsOf: Self.source).write(to: dst)
        let installed = try #require(check(env))
        #expect(installed.level == .ok && installed.detail.hasPrefix("installed at"))

        try Data("old".utf8).write(to: dst)
        let outdated = try #require(check(env))
        #expect(outdated.level == .warn && outdated.detail.hasPrefix("outdated at"))
        #expect(outdated.detail.hasSuffix("from the EditDay repo"))

        // Without the override (or with an empty one) the path is $HOME/.claude/skills.
        let fallback = try #require(check(["CLAUDE_SKILLS_DIR": ""]))
        #expect(fallback.detail.contains("\(root.path)/.claude/skills/editday/SKILL.md"))
    }
}
