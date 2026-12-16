import Foundation

/// A unique temporary directory, removed by `cleanup()`.
struct TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("editday-core-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

enum TestFiles {
    /// Repo root, derived from this file's location.
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // EditDayCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()

    static let fixturesDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)

    static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: fixturesDir.appendingPathComponent(name))
    }
}
