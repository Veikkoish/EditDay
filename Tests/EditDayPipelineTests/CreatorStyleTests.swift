import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct CreatorStyleTests {
    private func makeProject(default saved: CaptionDefault?, gain: Double? = nil) throws -> (URL, Project) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = EditDayPaths(home: root.appendingPathComponent("home"), userHome: root)
        let made = try NewProject(paths: paths).run(name: "Creator", projectsDir: root, captionDefault: saved, cameraGainDB: gain)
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

    @Test func cameraLevelIsKeptApartFromTheCaptionLook() throws {
        // No saved look, a look without a level, and a look that carries one: the level from Settings applies to all.
        let looks = [nil, CaptionDefault(preset: "outline", style: .default), CaptionDefault(preset: "outline", style: .default, cameraGainDB: -6)]
        for look in looks {
            let (root, project) = try makeProject(default: look, gain: -12)
            defer { try? FileManager.default.removeItem(at: root) }
            #expect(project.audioMix?.camera.gainDB == -12)
        }
        // Full volume undoes the level a look carries.
        let (root, full) = try makeProject(default: looks[2], gain: 0)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(full.audioMix?.camera.gainDB == 0)
    }

    @Test(arguments: [0, Double.nan]) func fullVolumeOrANonsenseLevelAddsNoMix(gain: Double) throws {
        let (root, project) = try makeProject(default: nil, gain: gain)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(project.audioMix == nil)
    }
}
