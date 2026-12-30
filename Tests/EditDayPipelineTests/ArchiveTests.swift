import EditDayCore
import EditDayMedia
import Foundation
import Synchronization
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia, .enabled(if: hasFFmpeg)) struct ArchiveTests {
    private final class Fixture: Sendable {
        let sb: Sandbox
        let dir: URL
        let id: String
        var store: ProjectStore { ProjectStore(directory: dir) }
        var bin: URL { sb.root.appendingPathComponent("trash") }

        init(copy: Bool = true, clips: [URL] = [], sandbox: Sandbox? = nil, name: String = "Käyttö @ 日本") async throws {
            let sb = try sandbox ?? Sandbox()
            self.sb = sb
            let new = try NewProject(paths: sb.paths).run(name: name, projectsDir: sb.projects)
            dir = URL(fileURLWithPath: new.path, isDirectory: true)
            id = try ProjectStore(directory: dir).load().id
            if !clips.isEmpty { _ = try await Ingest(paths: sb.paths).run(files: clips, copy: copy, projectDir: dir) }
        }

        func archive(trash: (@Sendable (URL) throws -> Void)? = nil,
                     progress: (@Sendable (ArchiveStep, Double) -> Void)? = nil) async throws -> ArchiveSummary {
            let bin = bin
            return try await ArchiveProject(paths: sb.paths, trash: trash ?? { try FileManager.default.moveItem(at: $0, to: bin) })
                .run(directory: dir, expectedID: id, projectsDir: sb.projects, progress: progress)
        }

        func restore(_ file: URL) async throws -> URL { try await RestoreArchive(paths: sb.paths).run(file, projectsDir: sb.projects) }

        /// What is left in the archive folder, working folders included.
        var leftovers: [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: ProjectArchives.directory(sb.projects).path)) ?? []
        }
    }

    /// A noisy clip at a phone's generous bit rate.
    private static func clip(_ sb: Sandbox, _ name: String, _ extra: [String] = [], turned: Bool = false) throws -> URL {
        let out = sb.root.appendingPathComponent(name)
        func run(_ arguments: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
            p.arguments = ["-y", "-v", "error"] + arguments
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
        }
        let flat = turned ? sb.root.appendingPathComponent("flat-" + name) : out
        try run(["-f", "lavfi", "-i", "testsrc=size=640x360:rate=30:duration=1", "-f", "lavfi", "-i", "sine=duration=1", "-shortest"]
            + (extra.isEmpty ? ["-pix_fmt", "yuv420p", "-c:v", "libx264", "-x264-params", "nal-hrd=cbr", "-b:v", "12M", "-minrate", "12M", "-maxrate", "12M", "-bufsize", "12M"] : extra)
            + [flat.path])
        if turned { try run(["-display_rotation", "-90", "-i", flat.path, "-c", "copy", out.path]) }
        return out
    }

    @Test func turnedFootageGetsSmallerAndUndoStillWorksAfterwards() async throws {
        let sb = try Sandbox()
        let fx = try await Fixture(clips: [Self.clip(sb, "IMG_1.MOV", turned: true)], sandbox: sb)
        _ = try fx.store.mutate(command: "test") { $0.timelineCleared = true; return "cleared" }
        let before = try fx.store.load(), media = fx.dir.appendingPathComponent("media/IMG_1.MOV")
        let was = try await MediaProbe.probe(media), size = try Data(contentsOf: media).count
        #expect(was.rotation == -90)

        let summary = try await fx.archive()
        #expect(summary.compressed == 1 && summary.untouched == 0)
        #expect(!FileManager.default.fileExists(atPath: fx.dir.path) && FileManager.default.fileExists(atPath: fx.bin.path))
        #expect(try Data(contentsOf: fx.bin.appendingPathComponent("media/IMG_1.MOV")).count == size, "the original is untouched")
        #expect(fx.leftovers == [summary.file.lastPathComponent])
        let listed = try ProjectArchives.list(paths: sb.paths, projectsDir: sb.projects)
        #expect(listed.map(\.title) == [before.title])

        let back = try await fx.restore(summary.file)
        #expect(back.standardizedFileURL.path == fx.dir.standardizedFileURL.path)
        let store = ProjectStore(directory: back)
        #expect(try store.load() == before)
        let now = try await MediaProbe.probe(back.appendingPathComponent("media/IMG_1.MOV"))
        #expect(now.rotation == was.rotation && now.displaySize == was.displaySize && now.hasAudio)
        #expect(try Data(contentsOf: back.appendingPathComponent("media/IMG_1.MOV")).count < size)
        #expect(try HistoryService(projectDir: back).undo().project.timelineCleared != true)
        #expect(FileManager.default.fileExists(atPath: summary.file.path), "the archive is kept")
    }

    @Test func linkedFootageIsPackedAsARealFile() async throws {
        let sb = try Sandbox()
        let clip = try Self.clip(sb, "linked.mov")
        let fx = try await Fixture(copy: false, clips: [clip], sandbox: sb)
        let summary = try await fx.archive()
        try FileManager.default.removeItem(at: clip)
        let back = try await fx.restore(summary.file)
        #expect(try await MediaProbe.probe(back.appendingPathComponent("media/linked.mov")).hasVideo)
    }

    @Test func aMissingLinkedFileIsRefused() async throws {
        let sb = try Sandbox()
        let clip = try Self.clip(sb, "gone.mov")
        let fx = try await Fixture(copy: false, clips: [clip], sandbox: sb)
        try FileManager.default.removeItem(at: clip)
        await #expect(throws: PipelineError.self) { try await fx.archive() }
        #expect(FileManager.default.fileExists(atPath: fx.dir.path) && fx.leftovers.isEmpty)
    }

    @Test func tenBitAndTransparentFootageStaysAsRecorded() async throws {
        let sb = try Sandbox()
        let hdr = try Self.clip(sb, "hdr.mov", ["-pix_fmt", "p010le", "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-b:v", "20M", "-tag:v", "hvc1",
                                                "-color_trc", "arib-std-b67", "-color_primaries", "bt2020", "-colorspace", "bt2020nc"])
        let alpha = try Self.clip(sb, "alpha.mov", ["-pix_fmt", "yuva444p10le", "-c:v", "prores_ks", "-profile:v", "4444"])
        let originals = try [hdr, alpha].map { try Data(contentsOf: $0) }
        let fx = try await Fixture(clips: [hdr, alpha], sandbox: sb)
        let summary = try await fx.archive()
        #expect(summary.compressed == 0 && summary.untouched == 2)
        let back = try await fx.restore(summary.file)
        #expect(try ["hdr.mov", "alpha.mov"].map { try Data(contentsOf: back.appendingPathComponent("media/" + $0)) } == originals)
    }

    @Test func aProjectEditedMeanwhileIsKept() async throws {
        let fx = try await Fixture()
        let dir = fx.dir
        await #expect(throws: PipelineError.self) {
            try await fx.archive(progress: { step, _ in
                guard case .checking = step else { return }
                _ = try? ProjectStore(directory: dir).mutate(command: "late") { $0.title += "!"; return "late" }
            })
        }
        #expect(try fx.store.load().title.hasSuffix("!"))
        #expect(fx.leftovers.isEmpty)
    }

    @Test func cancellingLeavesTheProjectAlone() async throws {
        let fx = try await Fixture()
        let running = Mutex<Task<ArchiveSummary, any Error>?>(nil)
        let gate = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate.stream { break }
            return try await fx.archive(progress: { step, _ in if case .packing = step { running.withLock { $0?.cancel() } } })
        }
        running.withLock { $0 = task }
        gate.continuation.yield()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(FileManager.default.fileExists(atPath: fx.dir.path) && fx.leftovers.isEmpty)
    }

    @Test func takenNamesGetANumberAndNothingIsReplaced() async throws {
        let fx = try await Fixture(name: "Demo")
        let first = try await fx.archive(trash: { _ in })
        let second = try await fx.archive(trash: { _ in })
        #expect(first.file.lastPathComponent == "Demo.zip" && second.file.lastPathComponent == "Demo 2.zip")
        let back = try await fx.restore(first.file)
        #expect(back.lastPathComponent == "Demo 2")
        #expect(try ProjectStore(directory: back).load().title == "Demo 2")
        #expect(try fx.store.load().title == "Demo")
    }

    @Test func aFailingTrashKeepsBoth() async throws {
        let fx = try await Fixture(name: "Demo")
        await #expect(throws: PipelineError.self) { try await fx.archive(trash: { _ in throw CocoaError(.fileWriteNoPermission) }) }
        #expect(FileManager.default.fileExists(atPath: fx.dir.path) && fx.leftovers == ["Demo.zip"])
    }

    @Test func aZipWithoutAProjectIsRefused() async throws {
        let fx = try await Fixture()
        let folder = fx.sb.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = fx.sb.root.appendingPathComponent("other.zip")
        try await ProjectArchives.run("/usr/bin/tar", ["--format", "zip", "-cf", zip.path, "-C", fx.sb.root.path, "other"], problem: "zip")
        await #expect(throws: PipelineError.self) { try await fx.restore(zip) }
        #expect(fx.leftovers.isEmpty)
    }
}
