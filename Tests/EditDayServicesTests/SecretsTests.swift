import Foundation
import Testing
@testable import EditDayServices

private func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("t2-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

@Suite struct SecretsTests {
    @Test func parsesEnvSyntax() {
        let parsed = Secrets.parse("""
        # comment
        A=1
        export B = "two words"
        C='single # kept'
        D=plain # trailing
        EMPTY=
        garbage line
        """)
        #expect(parsed["A"] == "1")
        #expect(parsed["B"] == "two words")
        #expect(parsed["C"] == "single # kept")
        #expect(parsed["D"] == "plain")
        #expect(parsed["EMPTY"] == "")
        #expect(parsed["garbage line"] == nil)
    }

    @Test func precedenceEnvThenHomeThenFile() throws {
        let home = try tempDir(); defer { try? FileManager.default.removeItem(at: home) }
        let extra = try tempDir(); defer { try? FileManager.default.removeItem(at: extra) }
        try "OPENAI_API_KEY=home\nBRAVE_API_KEY=home\nGIPHY_API_KEY=home".write(
            to: home.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let file = extra.appendingPathComponent("x.env")
        try "BRAVE_API_KEY=file\nPEXELS_API_KEY=file\nGIPHY_API_KEY=file".write(to: file, atomically: true, encoding: .utf8)
        let s = Secrets(environment: [
            "EDITDAY_HOME": home.path, "EDITDAY_ENV_FILE": file.path, "OPENAI_API_KEY": "env",
        ])
        #expect(s.value(for: "OPENAI_API_KEY") == "env")
        #expect(s.value(for: "BRAVE_API_KEY") == "home")
        #expect(s.value(for: "PEXELS_API_KEY") == "file")
        #expect(s.value(for: "PIXABAY_API_KEY") == nil)
        let p = Dictionary(uniqueKeysWithValues: s.presence(for: Secrets.knownKeys).map { ($0.key, $0.source) })
        #expect(p["OPENAI_API_KEY"] == .environment)
        #expect(p["BRAVE_API_KEY"] == .homeEnv)
        #expect(p["PEXELS_API_KEY"] == .envFile)
        #expect(p["PIXABAY_API_KEY"] == .some(nil))
    }

    @Test func defaultsToHomeDirectoryDotEditday() throws {
        let fakeHome = try tempDir(); defer { try? FileManager.default.removeItem(at: fakeHome) }
        let dir = fakeHome.appendingPathComponent(".editday")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "PIXABAY_API_KEY=abc".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let s = Secrets(environment: ["HOME": fakeHome.path])
        #expect(s.value(for: "PIXABAY_API_KEY") == "abc")
    }

    @Test func emptyEditdayHomeFallsBackAndTildeExpands() throws {
        let fakeHome = try tempDir(); defer { try? FileManager.default.removeItem(at: fakeHome) }
        let dir = fakeHome.appendingPathComponent(".editday")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "PIXABAY_API_KEY=abc".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let empty = Secrets(environment: ["HOME": fakeHome.path, "EDITDAY_HOME": ""])
        #expect(empty.value(for: "PIXABAY_API_KEY") == "abc")
        let tilde = Secrets(environment: ["HOME": fakeHome.path, "EDITDAY_HOME": "~/.editday"])
        #expect(tilde.value(for: "PIXABAY_API_KEY") == "abc")
    }

    @Test func knownKeysExcludeAnthropic() {
        #expect(!Secrets.knownKeys.contains("ANTHROPIC_API_KEY"))
        #expect(Set(["JAMENDO_CLIENT_ID", "FREESOUND_API_KEY"]).isSubset(of: Set(Secrets.knownKeys)))
    }
}
