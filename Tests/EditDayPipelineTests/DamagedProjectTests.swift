import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// A `project.json` broken by a hand edit comes back from `.history`.
@Suite struct DamagedProjectTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("damaged-" + UUID().uuidString)
    private var paths: EditDayPaths { EditDayPaths(environment: ["EDITDAY_HOME": root.appendingPathComponent("home").path, "HOME": root.path]) }

    private func project() throws -> (URL, ProjectStore) {
        let made = try NewProject(paths: paths).run(name: "Lamp", projectsDir: root.appendingPathComponent("projects"))
        let store = ProjectStore(directory: URL(fileURLWithPath: made.path, isDirectory: true))
        try store.mutate(command: "note") { $0.title = "Two"; return "two words" }
        return (store.directory, store)
    }

    private func breakFile(_ store: ProjectStore) throws -> Data {
        let broken = try Data(contentsOf: store.projectFile).dropLast(40)
        try broken.write(to: store.projectFile)
        return Data(broken)
    }

    @Test func historyBringsItBackAndKeepsTheDamagedFile() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (dir, store) = try project()
        let good = try store.load(), broken = try breakFile(store)

        #expect(throws: StoreError.self) { try store.load() }
        let listed = try ShowHistory().run(projectDir: dir)
        #expect(listed.damage != nil && listed.entries.first?.version == good.version)
        #expect(listed.humanLines.first?.contains("--revert") == true)

        let report = try ShowHistory().run(revert: good.version, projectDir: dir)
        #expect(report.newVersion == good.version && report.damage == nil)
        #expect(try store.load() == good)
        #expect(try Data(contentsOf: dir.appendingPathComponent("project.damaged.json")) == broken)
        // Undo and further edits work, and a second accident does not overwrite the first kept file.
        try store.mutate(command: "note") { $0.title = "One"; return "one word" }
        _ = try breakFile(store)
        try HistoryService(projectDir: dir).restoreDamaged()
        #expect(try store.load().title == "One")
        #expect(try Data(contentsOf: dir.appendingPathComponent("project.damaged.json")) == broken)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("project.damaged-2.json").path))
        #expect(try HistoryService(projectDir: dir).undo().project.title == "Two")
    }

    @Test func damagedVersionsInTheHistoryAreSkipped() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (dir, store) = try project()
        let version = try store.load().version, files = try store.historyFiles()
        try Data("{".utf8).write(to: store.historyDir.appendingPathComponent(try #require(files[version])))
        _ = try breakFile(store)
        #expect(try store.lastReadableVersion() == version - 1)
        #expect(throws: PipelineError.self) { try HistoryService(projectDir: dir).restoreDamaged(to: version) }
        #expect(try HistoryService(projectDir: dir).restoreDamaged().version == version + 1)
    }

    /// The folder keeps the newer name, so the title has to as well.
    @Test func anOlderVersionComesBackUnderTheCurrentTitle() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (dir, store) = try project()
        let version = try store.load().version
        try store.mutate(command: RenameProject.command) { $0.title = "New name"; return "renamed" }
        _ = try breakFile(store)
        try HistoryService(projectDir: dir).restoreDamaged(to: version)
        #expect(try store.load().title == "New name")
    }

    @Test func theLibraryShowsItAndHealthyOnesAreLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (dir, store) = try project()
        let bytes = try Data(contentsOf: store.projectFile)
        #expect(throws: PipelineError.self) { try HistoryService(projectDir: dir).restoreDamaged() }
        #expect(ProjectLibrary.damaged(dir) == nil)
        // A file from a newer app is not damaged.
        var newer = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        newer["schemaVersion"] = 99
        try JSONSerialization.data(withJSONObject: newer).write(to: store.projectFile)
        #expect(ProjectLibrary.damaged(dir) == nil)

        _ = try breakFile(store)
        let found = try ProjectLibrary.list(paths: paths, projectsDir: root.appendingPathComponent("projects"))
        let version = try store.lastReadableVersion()
        #expect(found.count == 1 && found.first?.restorable == version)
        #expect(found.first?.title == dir.lastPathComponent && found.first?.unavailable == nil)
    }

    @Test func anOpenProjectReportsTheDamageAndRecovers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (dir, store) = try project()
        let session = try await ProjectSession.open(dir, watch: false)
        var events = await session.events().makeAsyncIterator()
        _ = try breakFile(store)
        await session.reload()
        guard case .reloadFailed(let error) = await events.next() else { Issue.record("no failure reported"); return }
        #expect(error.isDamagedProject)
        try HistoryService(projectDir: dir).restoreDamaged()
        await session.reload()
        guard case .contentChanged = await events.next() else { Issue.record("the recovery is not reported"); return }
        #expect(await session.snapshot.project == (try store.load()))
    }

    @Test(arguments: [
        ("{\"schemaVersion\": 1,", "it is not valid JSON"),
        ("{\"schemaVersion\": 1}", "is missing"),
    ]) func theMessageSaysWhatIsWrong(json: String, expected: String) throws {
        #expect { try ProjectCoding.decode(Data(json.utf8), path: "/p/project.json") } throws: { error in
            let error = PipelineError.store(error as? StoreError ?? .locked(holderPID: nil))
            return error.isDamagedProject && error.message.contains(expected) && !error.message.contains("DecodingError")
        }
    }
}
