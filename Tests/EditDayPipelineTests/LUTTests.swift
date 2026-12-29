import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct LUTTests {
    /// Red and blue change places, green is halved.
    static func swapped(_ n: Int = 17, identity: Bool = false) -> Data {
        var text = "LUT_3D_SIZE \(n)\r\n"
        let top = Double(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = (Double(r) / top, Double(g) / top, Double(b) / top)
            text += identity ? "\(c.0) \(c.1) \(c.2)\r\n" : "\(c.2) \(c.1 / 2) \(c.0)\r\n"
        } } }
        return Data(text.utf8)
    }

    private func file(_ name: String, _ data: Data, in f: SessionFixture) throws -> URL {
        let folder = f.dir.deletingLastPathComponent().appendingPathComponent("downloads-\(f.dir.lastPathComponent)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func library(_ f: SessionFixture) -> LookLibrary {
        LookLibrary(paths: EditDayPaths(home: f.dir.appendingPathComponent("home"), userHome: f.dir))
    }

    @Test func importCopiesTheFileAndIsOneStep() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let before = try f.store.load(), url = try file("Kodak 2383.cube", Self.swapped(), in: f)
        let result = try await edits.applyLUT(url, ["video"], amount: 0.5)
        #expect(result.version == before.version + 1 && result.lines[0].contains("LUT Kodak 2383"))
        try FileManager.default.removeItem(at: url)  // the project is whole without it
        let lut = try #require(try f.store.load().grade?.lut)
        #expect(lut.name == "Kodak 2383" && lut.amount == 0.5 && lut.file.hasPrefix("assets/luts/"))
        var content = try await edits.open().content
        #expect(content.timeline.luts[lut.file]?.size == 17 && LUTFiles.problems(content.inputs.project, projectDir: f.dir).isEmpty)
        // The rest of the grade stays, also its strength.
        _ = try await edits.setGrade(["video"], fields: ["exposure=0.2", "lut.amount=0"])
        #expect(try f.store.load().grade?.lut?.amount == 0)
        _ = try await edits.applyLUT(nil, ["video"], amount: nil)
        #expect(try f.store.load().grade == ColorAdjust(exposure: 0.2))
        _ = try HistoryService(projectDir: f.dir).undo()
        content = try await edits.open().content
        #expect(content.timeline.grade?.lut?.file == lut.file && content.timeline.luts.count == 1)
        let other = try file("b.cube", Self.swapped(5), in: f)
        _ = try await edits.applyLUT(other, ["V1:c1"], amount: nil)
        #expect(try await edits.open().content.timeline.luts.count == 2)
        #expect(try await edits.open().content.differsOnlyInGrades(from: content))
    }

    @Test func aFileThatIsNoLUTChangesNothing() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir), version = try f.store.load().version
        let bad = [try file("photo.cube", Data([0xFF, 0xD8, 0, 1, 2]), in: f), f.dir, f.dir.appendingPathComponent("none.cube")]
        for url in bad { await #expect(throws: PipelineError.self) { _ = try await edits.applyLUT(url, ["video"], amount: nil) } }
        let pipe = f.dir.appendingPathComponent("pipe.cube")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        await #expect(throws: PipelineError.self) { _ = try await edits.applyLUT(pipe, ["video"], amount: nil) }
        #expect(try f.store.load().version == version && !FileManager.default.fileExists(atPath: f.dir.appendingPathComponent("assets/luts").path))
    }

    /// Missing, damaged, or outside the project: the video is drawn without it, and it is said.
    @Test func aMissingOneIsANoteAndNotACrash() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.applyLUT(file("a.cube", Self.swapped(), in: f), ["video"], amount: nil)
        let copy = f.dir.appendingPathComponent(try #require(try f.store.load().grade?.lut?.file))
        func messages() async throws -> [String] {
            let content = try await edits.open().content
            #expect(content.timeline.luts.isEmpty && GradeMath.cube(content.timeline.grade ?? ColorAdjust(), luts: content.timeline.luts) == nil)
            return ExportChecks.run(content, projectDir: f.dir).issues.map(\.message).filter { $0.contains("LUT") }
        }
        try Data("LUT_3D_SIZE 17\n0 0 0".utf8).write(to: copy)
        #expect(try await messages() == ["The LUT a cannot be read, so its colors do not show. Import it again."])
        try FileManager.default.removeItem(at: copy)
        #expect(try await messages() == ["The LUT a is missing, so its colors do not show. Import it again."])
        #expect(try await edits.gradeReport().humanLines.last?.contains("LUT a is missing") == true)
        try f.store.mutate(command: "t") { p in
            p.grade?.lut?.file = "../downloads-\(f.dir.lastPathComponent)/a.cube"
            return "outside"
        }
        #expect(try await messages().first?.contains("outside the project") == true)
    }

    /// A saved look takes its LUT along, to a project that never had it.
    @Test func aSavedLookCarriesItsLUT() async throws {
        let f = try SessionFixture(), other = try SessionFixture(), mine = library(f)
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.applyLUT(file("a.cube", Self.swapped(), in: f), ["video"], amount: 0.7)
        _ = try await edits.setGrade(["video"], fields: ["contrast=0.1"])
        let look = try await edits.saveLook("Friday", from: "video", note: "", library: mine)
        let lut = try #require(look.grade.lut)
        #expect(mine.saved.map(\.name) == ["Friday"] && mine.luts(of: mine.all).count == 1)
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent("assets"))
        _ = try await AgentEdits(projectDir: other.dir).applyLook("friday", ["video"], amount: nil, library: mine)
        #expect(try await AgentEdits(projectDir: other.dir).open().content.timeline.luts[lut.file] != nil)
        // Deleting the look takes its file, but not the project's.
        try mine.remove(try mine.look(named: "friday"))
        #expect(mine.luts(of: [look]).isEmpty && FileManager.default.fileExists(atPath: other.dir.appendingPathComponent(lut.file).path))
        await #expect(throws: PipelineError.self) { _ = try await edits.saveLook("Again", from: "video", note: "", library: mine) }
    }

    @Test func aLookOfAnotherProjectCannotWriteElsewhere() throws {
        let f = try SessionFixture(), other = try SessionFixture()
        try Self.swapped().write(to: f.dir.appendingPathComponent("x.cube"))
        var grade = ColorAdjust()
        for path in ["x.cube", "assets/luts/../../x.cube"] {
            grade.lut = AppliedLUT(name: "x", file: path)
            #expect(throws: PipelineError.self) { try LUTFiles.carry(grade, from: f.dir, to: other.dir) }
        }
        #expect(!FileManager.default.fileExists(atPath: other.dir.appendingPathComponent("x.cube").path))
    }
}
