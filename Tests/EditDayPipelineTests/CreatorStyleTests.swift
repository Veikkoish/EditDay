import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct CreatorStyleTests {
    private func makeProject(default saved: CaptionDefault?) throws -> (URL, Project) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = EditDayPaths(home: root.appendingPathComponent("home"), userHome: root)
        let made = try NewProject(paths: paths).run(name: "Creator", projectsDir: root, captionDefault: saved)
        let dir = URL(fileURLWithPath: made.path)
        return (root, try ProjectStore(directory: dir).load())
    }

    @Test func perVideoOverrideDoesNotChangeSavedDefault() throws {
        var style = CaptionStyle.default
        style.color = "#FFE600"
        style.size = 0.06
        let saved = CaptionDefault(preset: "outline", style: style)
        let (root, first) = try makeProject(default: saved)
        defer { try? FileManager.default.removeItem(at: root) }
        var edited = first
        edited.captions.color = "#00FF00"
        #expect(first.captions.color == "#FFE600")
        #expect(edited.captions.color == "#00FF00")
        let (root2, second) = try makeProject(default: saved)
        defer { try? FileManager.default.removeItem(at: root2) }
        #expect(second.captions.color == "#FFE600" && second.captions.size == 0.06)
    }

    @Test func savedDefaultRoundTripsAndNoDefaultKeepsPreset() throws {
        var style = CaptionStyle.default
        style.box = true
        let saved = CaptionDefault(preset: "outline", style: style)
        let decoded = try JSONDecoder().decode(CaptionDefault.self, from: JSONEncoder().encode(saved))
        #expect(decoded == saved)
        let (root, plain) = try makeProject(default: nil)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(plain.captions.color != "#FFE600")
    }

    @Test func cameraGainDefaultAppliesAndOldFormatStillDecodes() throws {
        let saved = CaptionDefault(preset: "outline", style: .default, cameraGainDB: -6)
        let (root, project) = try makeProject(default: saved)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(project.audioMix?.camera.gainDB == -6)
        let old = Data(#"{"preset":"outline","style":\#(String(decoding: try JSONEncoder().encode(CaptionStyle.default), as: UTF8.self))}"#.utf8)
        let decoded = try JSONDecoder().decode(CaptionDefault.self, from: old)
        #expect(decoded.cameraGainDB == nil)
        let (root2, plain) = try makeProject(default: decoded)
        defer { try? FileManager.default.removeItem(at: root2) }
        #expect(plain.audioMix == nil)
    }
}
