import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct HistoryServiceTests {
    func entry(_ v: Int, _ c: String) -> HistoryEntry { HistoryEntry(version: v, command: c, summary: "", time: nil, file: "") }

    @Test func replay() {
        let base = [entry(0, "create"), entry(1, "ingest"), entry(2, "cut")]
        #expect(HistoryService.state(of: base) == HistoryState(head: 2, undoTarget: 1, redoTarget: nil))
        let undone = base + [entry(3, "undo")]
        #expect(HistoryService.state(of: undone) == HistoryState(head: 3, undoTarget: 0, redoTarget: 2))
        let twice = undone + [entry(4, "undo")]
        #expect(HistoryService.state(of: twice) == HistoryState(head: 4, undoTarget: nil, redoTarget: 1))
        let redone = twice + [entry(5, "redo")]
        #expect(HistoryService.state(of: redone) == HistoryState(head: 5, undoTarget: 0, redoTarget: 2))
        let newEdit = redone + [entry(6, "roughcut")]
        #expect(HistoryService.state(of: newEdit) == HistoryState(head: 6, undoTarget: 1, redoTarget: nil))
        #expect(HistoryService.kind(of: "undo-2") == "undo" && HistoryService.kind(of: "script-set") == "script-set")
        #expect(HistoryService.version(ofFile: "0012-cut-2.json") == 12)
        #expect(HistoryService.command(ofFile: "0012-script-set.json") == "script-set")
    }

    @Test func revertUndoRedoAndHistoryCommand() throws {
        let fx = try SessionFixture()
        let service = HistoryService(projectDir: fx.dir)
        let v1 = try fx.store.load()
        try fx.store.mutate(command: "rename") { p in p.title = "Two"; return "renamed" }
        let reverted = try service.revert(to: v1.version)
        #expect(reverted.project.sameContent(as: v1) && reverted.version == v1.version + 2)
        #expect(throws: PipelineError.user("nothing to redo")) { try service.redo() }
        let undone = try service.undo()
        #expect(undone.project.title == "Two")
        #expect(throws: PipelineError.store(.conflict(expected: 0, found: undone.version))) {
            try service.undo(expectedVersion: 0)
        }
        #expect(throws: PipelineError.store(.modifiedExternally(path: fx.store.projectFile.path))) {
            try service.undo(expectedDigest: "0000000000000000")
        }
        let report = try ShowHistory().run(limit: 3, projectDir: fx.dir)
        #expect(report.entries.map(\.command) == ["undo", "revert", "rename"] && report.humanLines.count <= 30)
        #expect(report.humanLines[0].hasPrefix("history: \(report.total) versions"))
        let r2 = try ShowHistory().run(revert: 0, limit: 100, projectDir: fx.dir)
        #expect(r2.revertedTo == 0 && r2.humanLines.first?.hasPrefix("reverted to v0") == true)
        #expect(r2.humanLines.count <= 30)
        #expect(throws: PipelineError.user("no version 999 (latest is v\(r2.state.head))")) { try service.revert(to: 999) }
    }
}

@Suite(.heavyMedia) struct ProjectSessionTests {
    @Test func rebasesManualEditOnUnseenExternalWrite() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        try fx.store.mutate(command: "rename") { p in p.title = "External"; return "renamed" }
        let saved = try await session.removeWords(0...0)
        let disk = try fx.store.load()
        #expect(disk.title == "External" && saved.version == disk.version)
        #expect(await session.content.transcript.first?.kept == false)
        #expect(try fx.store.activity().suffix(2).map(\.command) == ["rename", "cut"])
    }

    @Test func rebasesOverHandEditWithSameVersion() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let before = await session.snapshot
        let text = try String(contentsOf: fx.store.projectFile, encoding: .utf8)
            .replacingOccurrences(of: "\"title\" : \"A Title\"", with: "\"title\" : \"Hand\"")
        try text.write(to: fx.store.projectFile, atomically: true, encoding: .utf8)
        let saved = try await session.removeWords(0...0)
        #expect(saved.version == before.version + 2 && saved.project.title == "Hand")
    }

    @Test func undoRefusesUnseenExternalEdit() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        try await session.removeWords(0...0)
        try fx.store.mutate(command: "rename") { p in p.title = "Ext"; return "renamed" }
        let stale = await session.snapshot.version
        await #expect(throws: PipelineError.store(.conflict(expected: stale, found: stale + 1))) {
            try await session.undo()
        }
        #expect(await session.snapshot.project.title == "Ext")  // reloaded; the next undo undoes the rename
        let undone = try await session.undo()
        #expect(undone.project.title == "A Title" && undone.project.cuts.count >= 1)
    }

    @Test func undoAfterHandEditKeepsItRecoverable() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        try await session.removeWords(0...0)
        let text = try String(contentsOf: fx.store.projectFile, encoding: .utf8)
            .replacingOccurrences(of: "\"title\" : \"A Title\"", with: "\"title\" : \"Hand\"")
        try text.write(to: fx.store.projectFile, atomically: true, encoding: .utf8)
        await session.reload()
        let v = await session.snapshot.version
        let undone = try await session.undo()  // records the hand edit as v+1, then undoes it
        #expect(undone.version == v + 2 && undone.project.title == "A Title" && undone.project.cuts.count == 1)
        #expect(try HistoryService(projectDir: fx.dir).list(limit: 2).map(\.command) == ["undo", "external-edit"])
        let redone = try await session.redo()
        #expect(redone.project.title == "Hand")
    }

    /// An edit in the app must not swallow a hand edit: undo takes back the app's edit only.
    @Test func undoOfAnAppEditKeepsAnEarlierHandEdit() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let text = try String(contentsOf: fx.store.projectFile, encoding: .utf8)
            .replacingOccurrences(of: "\"title\" : \"A Title\"", with: "\"title\" : \"Hand\"")
        try text.write(to: fx.store.projectFile, atomically: true, encoding: .utf8)
        await session.reload()
        let v = await session.snapshot.version
        #expect(try await session.removeWords(0...0).version == v + 2)
        #expect(try HistoryService(projectDir: fx.dir).list(limit: 2).last?.command == "external-edit")
        let undone = try await session.undo()
        #expect(undone.project.title == "Hand" && undone.project.cuts.isEmpty)
        #expect(try await session.undo().project.title == "A Title")
    }

    @Test func captionTextEdit() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        let first = try #require(await session.content.captions.first)
        #expect(!first.overridden)
        try await session.setCaptionText(card: first.card, text: "Hi!")
        let edited = try #require(await session.content.captions.first)
        #expect(edited.text == "Hi!" && edited.overridden && edited.originalText == first.originalText)
        #expect(try fx.store.load().captions.overrides.first?.start == SessionFixture.words[0].start)
        try await session.setCaptionText(card: first.card, text: nil)
        #expect(await session.content.captions.first?.text == first.text)
        await #expect(throws: PipelineError.user("no caption card 99")) { try await session.setCaptionText(card: 99, text: "x") }
        await #expect(throws: PipelineError.user("word range 5–9 is outside 0–6")) { try await session.removeWords(5...9) }
    }

    @Test func contentOutputTimes() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir, watch: false)
        try await session.removeWords(0...2)
        let content = await session.content
        #expect(content.transcript.prefix(3).allSatisfy { !$0.kept && $0.outputStart == nil })
        let second = content.transcript[3]
        #expect(second.kept && (second.outputStart ?? -1) >= 0 && (second.outputStart ?? 9) < 0.5)
        #expect(content.captions.allSatisfy { $0.outputStart >= 0 && $0.outputEnd <= content.duration + 1e-9 })
        #expect(content.wordIndex(atOutput: (second.outputStart ?? 0) + 0.1) == 3)
    }

    @Test func watcherSeesInProcessWritesHandEditsAndActivityReset() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir)
        defer { Task { await session.close() } }
        let log = await EventLog(session)
        let v = await session.snapshot.version
        for i in 1...3 {
            try fx.store.mutate(command: "rename") { p in p.title = "T\(i)"; return "t\(i)" }
            let hit = await log.waitFor(timeout: .seconds(15)) {
                if case .projectChanged(_, let new, _) = $0 { return new.version == v + i }
                return false
            }
            #expect(hit != nil, "write \(i) not seen (watcher did not re-arm after the atomic rename?)")
        }
        // Hand edit: same version, different bytes.
        let text = try String(contentsOf: fx.store.projectFile, encoding: .utf8)
            .replacingOccurrences(of: "\"T3\"", with: "\"Hand\"")
        try text.write(to: fx.store.projectFile, atomically: true, encoding: .utf8)
        let hand = await log.waitFor(timeout: .seconds(15)) {
            if case .projectChanged(_, let new, _) = $0 { return new.project.title == "Hand" }
            return false
        }
        #expect(hand != nil)
        // Activity log deleted and recreated.
        try FileManager.default.removeItem(at: fx.store.activityFile)
        try fx.store.mutate(command: "after-reset") { p in p.title = "R"; return "r" }
        let reset = await log.waitFor(timeout: .seconds(15)) {
            if case .activityAppended(let a) = $0 { return a.contains { $0.command == "after-reset" } }
            return false
        }
        #expect(reset != nil)
        // The hand edit above is recorded as its own version before the mutation.
        #expect(await session.activity.map(\.command) == ["external-edit", "after-reset"])
        // Derived change without a project change.
        try "[]".write(to: fx.dir.appendingPathComponent(TranscriptFiles.captionsFile), atomically: true, encoding: .utf8)
        let content = await log.waitFor(timeout: .seconds(15)) {
            if case .contentChanged = $0 { return true }
            return false
        }
        #expect(content != nil)
        #expect(await log.appendedActivity().map(\.command).filter { $0 == "rename" }.count == 3)
        await log.stop()
    }

    @Test func eventsFinishOnClose() async throws {
        let fx = try SessionFixture()
        let session = try await ProjectSession.open(fx.dir)
        let stream = await session.events()
        await session.close()
        var count = 0
        for await _ in stream { count += 1 }
        #expect(count == 0)
    }
}

@Suite(.heavyMedia) struct ImportAndLibraryTests {
    @Test func kinds() {
        #expect(ImportFiles.kind(of: URL(fileURLWithPath: "/a/clip.MOV")) == .movie)
        #expect(ImportFiles.kind(of: URL(fileURLWithPath: "/a/clip.mp4")) == .movie)
        #expect(ImportFiles.kind(of: URL(fileURLWithPath: "/a/s.md")) == .script)
        #expect(ImportFiles.kind(of: URL(fileURLWithPath: "/a/s.txt")) == .script)
        #expect(ImportFiles.kind(of: URL(fileURLWithPath: "/a/p.png")) == .image)
        #expect(ImportFiles.kind(of: URL(fileURLWithPath: "/a/x.zip")) == .unsupported)
    }

    @Test func importsScriptImagesIntoOpenProject() async throws {
        let fx = try SessionFixture()
        let script = fx.sb.root.appendingPathComponent("talk.md")
        try "# Talk\nhello there friend second part here now".write(to: script, atomically: true, encoding: .utf8)
        let image = fx.sb.root.appendingPathComponent("pic.png")
        try Data([0x89, 0x50]).write(to: image)
        let other = fx.sb.root.appendingPathComponent("x.zip")
        try Data().write(to: other)
        let s = try await ImportFiles(paths: fx.sb.paths).run(files: [script, image, image, other], projectDir: fx.dir)
        #expect(s.script == "talk.md" && s.images == ["assets/inbox/pic.png", "assets/inbox/pic-2.png"])
        #expect(s.skipped == ["x.zip"] && s.createdProject == nil)
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("script.md").path))
        await #expect(throws: PipelineError.noActiveProject) {
            try await ImportFiles(paths: fx.sb.paths).run(files: [script], projectDir: nil, projectsDir: fx.sb.projects)
        }
    }

    @Test func m4aImportsIntoInboxUnchanged() async throws {
        let fx = try SessionFixture()
        let memo = fx.sb.root.appendingPathComponent("Memo.M4A")
        let bytes = Data([0x00, 0x01, 0x02, 0x03])
        try bytes.write(to: memo)
        #expect(ImportFiles.kind(of: memo) == .audio)
        let before = try fx.store.load()
        let s = try await ImportFiles(paths: fx.sb.paths).run(files: [memo], projectDir: fx.dir)
        #expect(s.audio == ["assets/inbox/Memo.M4A"] && s.skipped.isEmpty && s.ingest == nil)
        #expect(try Data(contentsOf: fx.dir.appendingPathComponent("assets/inbox/Memo.M4A")) == bytes)
        #expect(try fx.store.load().sources == before.sources)
        await #expect(throws: PipelineError.noActiveProject) {
            try await ImportFiles(paths: fx.sb.paths).run(files: [memo], projectDir: nil, projectsDir: fx.sb.projects)
        }
    }

    @Test(.enabled(if: hasFFmpeg)) func movieWithoutProjectCreatesOne() async throws {
        let sb = try Sandbox()
        let clip = try sb.makeClip(name: "My Clip.mp4")
        let s = try await ImportFiles(paths: sb.paths).run(files: [clip], projectDir: nil, projectsDir: sb.projects)
        #expect(s.createdProject == "my-clip" && s.ingest?.added.count == 1)
        let imported = try ProjectStore(directory: URL(fileURLWithPath: s.projectDir)).load()
        #expect(imported.sources.count == 1 && TimelineBuilder.effectiveCuts(imported).isEmpty)
        #expect(imported.canStartAutomaticEdit)
        // Dragging it to V1 places it once, not on top of an implicit copy.
        let session = try await ProjectSession.open(URL(fileURLWithPath: s.projectDir), watch: false)
        let placed = try await session.insertPicture(file: clip, at: 0, expected: EditBase(await session.snapshot))
        #expect(placed.project.sources.count == 1 && TimelineBuilder.effectiveCuts(placed.project).count == 1)
        let again = try await ImportFiles(paths: sb.paths).run(files: [clip], projectDir: nil, projectsDir: sb.projects)
        #expect(again.createdProject == "my-clip-2" && again.projectDir.hasSuffix(" 2"))
        let list = try ProjectLibrary.list(paths: sb.paths, projectsDir: sb.projects)
        #expect(list.count == 2 && list.filter(\.isActive).map(\.projectId) == ["my-clip-2"])
    }

    @Test func libraryListsProjectsAndActive() throws {
        let fx = try SessionFixture()
        try FileManager.default.createDirectory(at: fx.sb.projects.appendingPathComponent("junk"), withIntermediateDirectories: true)
        let list = try ProjectLibrary.list(paths: fx.sb.paths, projectsDir: fx.sb.projects)
        #expect(list.count == 1 && list[0].isActive && list[0].path == fx.dir.standardizedFileURL.path)
        #expect(throws: PipelineError.self) { try ProjectLibrary.setActive(fx.sb.projects, paths: fx.sb.paths) }
        #expect(try ProjectLibrary.list(paths: fx.sb.paths, projectsDir: fx.sb.projects) == list)
    }
}

@Suite(.heavyMedia) struct PreviewTests {
    @Test func volumeNeverBoosts() {
        #expect(PreviewBuilder.volume(forGainDB: 6) == 1)
        #expect(abs(PreviewBuilder.volume(forGainDB: -6) - 0.501) < 0.01)
    }

    @MainActor @Test(.enabled(if: hasFFmpeg)) func playerItemAndStillFrame() async throws {
        let fx = try SessionFixture(video: true)
        let session = try await ProjectSession.open(fx.dir, watch: false)
        try await session.removeWords(0...2)
        var item: PreviewItem? = try await PreviewBuilder.makePlayerItem(session)
        let renderID = try #require(item?.renderID)
        #expect(OverlayRegistry.provider(for: renderID) != nil)
        #expect(abs((item?.duration ?? 0) - (await session.content.duration)) < 1e-6)
        #expect(item?.playerItem.videoComposition != nil && item?.playsAtRawLevel == false)
        item = nil
        #expect(OverlayRegistry.provider(for: renderID) == nil)  // unregistered on release

        let caption = try #require(await session.content.captions.first)
        let image = try await StillFrame.image(session, atOutput: (caption.outputStart + caption.outputEnd) / 2)
        #expect(image.width == 540 && image.height == 960)
        // Captions are drawn: the caption frame differs from a frame of the same video without captions.
        try await session.setCaptionText(card: caption.card, text: "")
        let bare = try await StillFrame.image(session, atOutput: (caption.outputStart + caption.outputEnd) / 2)
        #expect(Self.bytes(image) != Self.bytes(bare))
    }

    static func bytes(_ image: CGImage) -> Data? {
        image.dataProvider?.data as Data?
    }

    @Test(.enabled(if: hasFFmpeg)) func renderReportsProgress() async throws {
        let fx = try SessionFixture(video: true)
        let seen = ProgressBox()
        let s = try await RenderProject(paths: fx.sb.paths).run(preview: true, projectDir: fx.dir) { seen.add($0) }
        #expect(s.preview && s.seconds > 5)
        let values = seen.values
        #expect(!values.isEmpty && (values.max() ?? 0) > 0.9 && values.allSatisfy { $0 >= 0 && $0 <= 1.0001 })
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    func add(_ v: Double) { lock.withLock { stored.append(v) } }
    var values: [Double] { lock.withLock { stored } }

    /// Only Undo brought a hidden caption back: it was in no list.
    @Test func aHiddenCaptionIsListedAndCanComeBack() async throws {
        let f = try SessionFixture()
        let session = try await ProjectSession.open(f.dir, watch: false)
        let shown = await session.content.captions
        try #require(shown.count > 1)
        #expect(await session.content.hiddenCaptions.isEmpty)
        for empty in ["", " \n"] {
            _ = try await session.setCaptionText(card: shown[0].card, text: empty)
            let content = await session.content
            #expect(content.captions.map(\.text) == shown.dropFirst().map(\.text))
            #expect(content.hiddenCaptions == [HiddenCaption(card: shown[0].card, text: shown[0].text, outputStart: shown[0].outputStart, outputEnd: shown[0].outputEnd)])
            _ = try await session.setCaptionText(card: shown[0].card, text: nil)
            #expect(await session.content.captions == shown)
            #expect(await session.content.hiddenCaptions.isEmpty)
        }
        // With its words cut there is nothing to bring back.
        _ = try await session.setCaptionText(card: shown[0].card, text: "")
        let card = await session.content.inputs.detailed.cards[shown[0].card]
        _ = try await session.removeWords(try #require(card.firstWord)...(try #require(card.lastWord)))
        #expect(await session.content.hiddenCaptions.isEmpty)
    }
}
