import EditDayCore
import EditDayMedia
import EditDayServices
import Foundation
import Testing
@testable import EditDayPipeline


/// Temp EDITDAY_HOME + projects dir, removed on deinit.
final class Sandbox: @unchecked Sendable {
    let root: URL
    let paths: EditDayPaths
    var projects: URL { root.appendingPathComponent("projects", isDirectory: true) }

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("editday-t3-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("projects"), withIntermediateDirectories: true)
        paths = EditDayPaths(home: root.appendingPathComponent("home"), userHome: root)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func makeProject(name: String = "My Test", title: String = "A Title", script: Bool = false) throws -> NewProjectSummary {
        var scriptURL: URL?
        if script {
            let url = root.appendingPathComponent("script.md")
            try "hello script".write(to: url, atomically: true, encoding: .utf8)
            scriptURL = url
        }
        return try NewProject(paths: paths).run(name: name, title: title, scriptFile: scriptURL, projectsDir: projects)
    }

    /// 1 s 320x240 clip with audio, via ffmpeg.
    func makeClip(name: String = "clip.mp4") throws -> URL {
        let out = root.appendingPathComponent(name)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
        p.arguments = ["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=30:duration=1",
                       "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-shortest", "-pix_fmt", "yuv420p", out.path]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return out
    }
}


@Suite struct NewProjectTests {
    @Test func numbersFormatWithoutCrashing() {
        #expect(Format.number(2) == "2" && Format.number(0.254) == "0.25" && Format.timestamp(61.25) == "01:01.3")
        for value in [Double.nan, .infinity, 1e19, -1e308] { #expect(!Format.number(value).isEmpty && !Format.timestamp(value).isEmpty) }
        #expect(counted(1, "cut") == "1 cut" && counted(0, "cut") == "0 cuts")
    }

    @Test func errorsReadAsTextEverywhere() {
        let errors: [any Error] = [MediaError.noTracks(path: "x.txt"), StoreError.conflict(expected: 1, found: 2),
                                   RenderError.missingSource(id: "a"), PipelineError.noActiveProject]
        for error in errors {
            #expect(!error.localizedDescription.contains("couldn’t be completed") && !error.localizedDescription.contains("EditDay"))
        }
        #expect(MediaError.noSound(path: "/a/x.mp4").localizedDescription == "there is no sound in x.mp4")
        #expect(MediaError.noTracks(path: "x.txt").localizedDescription == "no audio or video tracks in x.txt")
    }

    @Test func createsTreeAndActive() throws {
        let sb = try Sandbox()
        let s = try sb.makeProject(script: true)
        #expect(s.id == "my-test")
        let dir = URL(fileURLWithPath: s.path)
        for f in ["project.json", "CLAUDE.md", "script.md", "media", "derived", ".history"] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(f).path), "\(f)")
        }
        let claude = try String(contentsOf: dir.appendingPathComponent("CLAUDE.md"), encoding: .utf8)
        #expect(claude.contains("A Title"))
        #expect(!claude.contains("{{title}}"))
        let active = try #require(try ActiveProject.load(paths: sb.paths))
        #expect(active.path == s.path)
        #expect(try ProjectStore(directory: dir).load().title == "A Title")
    }

    @Test func refusesDuplicate() throws {
        let sb = try Sandbox()
        _ = try sb.makeProject()
        #expect(throws: PipelineError.self) { try sb.makeProject() }
        do { _ = try sb.makeProject() } catch let error as PipelineError {
            #expect(error.exitCode == 1)
            if case .store(.alreadyExists) = error {} else { Issue.record("wrong error \(error)") }
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test func rejectsUnknownLayout() throws {
        let sb = try Sandbox()
        do {
            _ = try NewProject(paths: sb.paths).run(name: "x", layout: "abroll", projectsDir: sb.projects)
            Issue.record("expected throw")
        } catch {
            #expect(error.exitCode == 1)
            #expect(error.message.contains("abroll") && error.message.contains("ab-roll") && error.message.contains("cutout"))
        }
        #expect(!FileManager.default.fileExists(atPath: sb.projects.appendingPathComponent("x").path))
        #expect(throws: Never.self) { try NewProject(paths: sb.paths).run(name: "y", layout: "cutout", projectsDir: sb.projects) }
    }

    @Test func slugify() {
        #expect(ProjectResolver.slugify("  How SIM—cards! ") == "how-sim-cards")
        #expect(ProjectResolver.slugify("!!!") == nil)
    }
}

@Suite struct IngestStatusTests {
    @Test(.enabled(if: hasFFmpeg)) func ingestIsIdempotentAndStatusListsIt() async throws {
        let sb = try Sandbox()
        let proj = try sb.makeProject()
        let dir = URL(fileURLWithPath: proj.path)
        let clip = try sb.makeClip()
        let ingest = Ingest(paths: sb.paths)

        let first = try await ingest.run(files: [clip], copy: false, projectDir: dir)
        #expect(first.added.count == 1)
        let item = try #require(first.added.first)
        #expect(item.id == "a")
        #expect(item.role == "talent")
        #expect(item.width == 320 && item.height == 240)
        #expect(item.rotation == 0)
        #expect(abs(item.duration - 1) < 0.2)

        let project = try ProjectStore(directory: dir).load()
        let src = try #require(project.sources.first)
        #expect(src.mediaId.hasPrefix("sha256:"))
        #expect(src.path == "media/clip.mp4")
        #expect(src.hasAudio == true)
        #expect(src.display == PixelSize(width: 320, height: 240))
        #expect(project.version == 1)

        let second = try await ingest.run(files: [clip], copy: false, projectDir: dir)
        #expect(second.added.isEmpty)
        #expect(second.alreadyIngested == ["clip.mp4"])
        #expect(try ProjectStore(directory: dir).load().sources.count == 1)
        #expect(try ProjectStore(directory: dir).load().version == 1)

        let status = try Status().run(projectDir: dir)
        #expect(status.sources.count == 1)
        #expect(status.warnings.isEmpty)
        #expect(status.humanLines.contains { $0.contains("320×240") && $0.contains("rot 0") })

        // Break the symlink target: status warns.
        try FileManager.default.removeItem(at: clip)
        #expect(try Status().run(projectDir: dir).warnings.contains { $0.contains("missing on disk") })
    }

    @Test(.enabled(if: hasFFmpeg)) func reingestCreatesNoSymlinkAndNoVersionBump() async throws {
        let sb = try Sandbox()
        let dir = URL(fileURLWithPath: try sb.makeProject().path)
        let clip = try sb.makeClip()
        let dup = try sb.makeClip(name: "dup.mp4")
        try FileManager.default.removeItem(at: dup)
        try FileManager.default.copyItem(at: clip, to: dup)
        let ingest = Ingest(paths: sb.paths)
        _ = try await ingest.run(files: [clip], copy: false, projectDir: dir)
        let versionBefore = try ProjectStore(directory: dir).load().version
        let r = try await ingest.run(files: [dup], copy: false, projectDir: dir)
        #expect(r.added.isEmpty && r.alreadyIngested == ["dup.mp4"])
        #expect(r.humanLines.contains("already ingested: dup.mp4"))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("media/dup.mp4").path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: dir.appendingPathComponent("media/dup.mp4").path)) == nil)
        #expect(try ProjectStore(directory: dir).load().version == versionBefore)
    }

    @Test func missingFileFailsAndEmptyProjectWarns() async throws {
        let sb = try Sandbox()
        let dir = URL(fileURLWithPath: try sb.makeProject().path)
        await #expect(throws: PipelineError.self) {
            try await Ingest(paths: sb.paths).run(files: [sb.root.appendingPathComponent("nope.mp4")], copy: false, projectDir: dir)
        }
        #expect(try Status().run(projectDir: dir).warnings.contains { $0.contains("no sources") })
    }

    @Test func nextIds() {
        let sources = (0..<26).map { Source(id: String(UnicodeScalar(UInt8(97 + $0))), mediaId: "m\($0)", path: "p", duration: 1) }
        #expect(Ingest.nextId(in: sources) == "s27")
        #expect(Ingest.nextId(in: []) == "a")
    }
}

@Suite struct ExitCodeTests {
    @Test func mapping() {
        #expect(PipelineError.store(.notFound(path: "p")).exitCode == 1)
        #expect(PipelineError.store(.alreadyExists(path: "p")).exitCode == 1)
        #expect(PipelineError.store(.mutationFailed(command: "c", message: "m")).exitCode == 1)
        #expect(PipelineError.user("x").exitCode == 1)
        #expect(PipelineError.store(.conflict(expected: 1, found: 2)).exitCode == 2)
        #expect(PipelineError.store(.locked(holderPID: nil)).exitCode == 2)
        #expect(PipelineError.toolMissing("ffmpeg").exitCode == 3)
    }
}

@Suite struct OpenAndResolveTests {
    @Test func openByNameAndPath() throws {
        let sb = try Sandbox()
        let proj = try sb.makeProject(name: "alpha", title: "alpha")
        try Config(projectsDir: sb.projects.path).save(paths: sb.paths)
        _ = try sb.makeProject(name: "beta", title: "beta")
        let byName = try OpenProject(paths: sb.paths).run(nameOrPath: "alpha")
        #expect(byName.path == proj.path)
        #expect(try ActiveProject.load(paths: sb.paths)?.path == proj.path)
        let byPath = try OpenProject(paths: sb.paths).run(nameOrPath: sb.projects.appendingPathComponent("beta").path)
        #expect(byPath.id == "beta")
        #expect(throws: PipelineError.self) { try OpenProject(paths: sb.paths).run(nameOrPath: "ghost") }
    }

    @Test func noActiveProjectError() throws {
        let sb = try Sandbox()
        #expect(throws: PipelineError.noActiveProject) { try ProjectResolver.resolve(explicit: nil, paths: sb.paths, environment: [:]) }
        // A pinned project beats the one open in the app; naming one beats both.
        let pinned = ["EDITDAY_PROJECT": "/tmp/pinned"]
        #expect(try ProjectResolver.resolve(explicit: nil, paths: sb.paths, environment: pinned).path == "/tmp/pinned")
        #expect(try ProjectResolver.resolve(explicit: "/tmp/named", paths: sb.paths, environment: pinned).path == "/tmp/named")
        #expect(PipelineError.noActiveProject.message == "no active project; run eday new or eday open")
    }
}

@Suite struct DoctorTests {
    @Test func keysByNameOnly() throws {
        let sb = try Sandbox()
        let sentinel = "SENTINEL-SECRET-VALUE-12345"
        let env = ["EDITDAY_HOME": sb.paths.home.path, "OPENAI_API_KEY": sentinel, "PEXELS_API_KEY": sentinel]
        let secrets = Secrets(environment: env, paths: sb.paths)
        let summary = Doctor(paths: sb.paths, secrets: secrets).run()
        let text = summary.humanLines.joined(separator: "\n")
        let json = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        #expect(!text.contains(sentinel))
        #expect(!json.contains(sentinel))
        #expect(text.contains("OPENAI_API_KEY"))
        let openai = try #require(summary.checks.first { $0.name == "OPENAI_API_KEY" })
        #expect(openai.level == .ok)
        #expect(try #require(summary.checks.first { $0.name == "BRAVE_API_KEY" }).level == .warn)
        #expect(summary.checks.contains { $0.name == "whisper model" && $0.level == .warn })
    }

    @Test func missingFFmpegFails() throws {
        let sb = try Sandbox()
        let doctor = Doctor(paths: sb.paths, secrets: Secrets(environment: [:], paths: sb.paths), searchDirs: [sb.root.path])
        #expect(doctor.run().level == .fail)
    }
}
