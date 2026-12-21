import Foundation
import Testing
@testable import EditDayCore

@Suite struct ConfigTests {
    @Test func pathsUseEditDayHomeOrDefault() {
        let custom = EditDayPaths(environment: ["EDITDAY_HOME": "/tmp/fbhome", "HOME": "/Users/x"])
        #expect(custom.home.path == "/tmp/fbhome")
        #expect(custom.configFile.path == "/tmp/fbhome/config.json")
        let fallback = EditDayPaths(environment: ["HOME": "/Users/x"])
        #expect(fallback.home.path == "/Users/x/.editday")
        #expect(fallback.expand("~/Movies/EditDay").path == "/Users/x/Movies/EditDay")
    }

    @Test func configDefaultsWhenMissing() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let paths = EditDayPaths(environment: ["EDITDAY_HOME": tmp.url.path, "HOME": "/Users/x"])
        let config = try Config.load(paths: paths)
        #expect(config.projectsDir == "~/Movies/EditDay-Projects")
        #expect(config.scriptsDir == "~/Documents/EditDay/Scripts")
        #expect(config.footageDirs.isEmpty)
        #expect(config.budgets.isEmpty)
        #expect(config.speechEngine == "whisper")
        #expect(config.scriptMatchThreshold == 0.35)
        #expect(config.projectsURL(paths: paths).path == "/Users/x/Movies/EditDay-Projects")
    }

    @Test func configPreservesUnknownKeys() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let paths = EditDayPaths(environment: ["EDITDAY_HOME": tmp.url.path])
        let raw = #"{"projectsDir":"/p","budgets":{"openai":5.5},"theme":{"dark":true},"retries":3}"#
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        try Data(raw.utf8).write(to: paths.configFile)
        var config = try Config.load(paths: paths)
        #expect(config.projectsDir == "/p")
        #expect(config.budgets["openai"] == 5.5)
        #expect(config.extras["theme"] == ["dark": true])
        config.footageDirs = ["/f"]
        try config.save(paths: paths)
        let reloaded = try Config.load(paths: paths)
        #expect(reloaded == config)
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: paths.configFile))
        #expect(json["retries"] == 3)
    }

    @Test func activeProjectRoundTrip() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let paths = EditDayPaths(environment: ["EDITDAY_HOME": tmp.url.path])
        #expect(try ActiveProject.load(paths: paths) == nil)
        let active = ActiveProject(path: "/w/sim", setAt: Date(timeIntervalSince1970: 1_800_000_000))
        try active.save(paths: paths)
        #expect(try ActiveProject.load(paths: paths) == active)
        let text = try String(contentsOf: paths.activeFile, encoding: .utf8)
        #expect(text.contains("2027-01-15T08:00:00Z"))
        let now = ActiveProject(path: "/w/now")
        try now.save(paths: paths)
        #expect(try ActiveProject.load(paths: paths) == now)
        try Data(#"{"path":"/w/x","setAt":"2027-01-15T08:00:00.123Z"}"#.utf8).write(to: paths.activeFile)
        #expect(try ActiveProject.load(paths: paths)?.path == "/w/x")
        try ActiveProject.clear(paths: paths)
        #expect(try ActiveProject.load(paths: paths) == nil)
    }
}
