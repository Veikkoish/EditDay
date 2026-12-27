import CoreGraphics
import EditDayCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditDayPipeline

/// End-to-end: every timeline / inspector / word edit through `ProjectSession`, verified with the built `eday`.
/// Runs on a temp fixture, or directly on `$EDITDAY_E2E_PROJECT` (point it at a copy: the test edits it).
@Suite(.serialized) struct TimelineE2ETests {
    @Test func everyEditIsOneVersionVisibleToEdayAndUndoable() async throws {
        let eday = try #require(builtEday(), "run swift build first")
        let env = try TimelineE2EProject.make()
        let dir = env.dir
        let session = try await ProjectSession.open(dir, watch: false)
        var before: [(project: Project, command: String)] = []

        func step(_ command: String,
                  _ body: (EditBase, SessionContent) async throws -> Void) async throws {
            let snapshot = await session.snapshot
            try await body(EditBase(snapshot), await session.content)
            let after = await session.snapshot
            #expect(after.version == snapshot.version + 1, "\(command)")
            let report = try await env.edayJSON(eday, ["history", "--json"], as: HistoryReport.self)
            #expect(report.entries.first?.command == command)
            #expect(report.entries.first?.version == after.version)
            before.append((snapshot.project, command))
        }
        func listed(_ id: String) async throws -> CutawayListSummary.Item? {
            try await env.edayJSON(eday, ["cutaway", "list", "--json"], as: CutawayListSummary.self).cutaways.first { $0.id == id }
        }
        func proposal(_ id: String, _ handle: CutawayDrag.Handle, _ content: SessionContent) throws -> CutawayDrag.Proposal {
            let c = try #require(content.inputs.project.cutaways.first { $0.id == id })
            let range = try #require(TimelineBuilder.soloOutputRange(of: c, project: content.inputs.project, words: content.inputs.words))
            let grid = WordGrid(words: content.inputs.words?.words ?? [], map: content.map, sourceId: content.sourceId)
            let mine = try #require(grid.kept.firstIndex { .word($0.index) == c.start })
            let delta: Double
            switch handle {
            case .body: delta = grid.kept[mine + 2].outputStart - range.lowerBound
            case .start: delta = grid.kept[mine + 2].outputStart - range.lowerBound
            case .end:
                let end = try #require(grid.kept.firstIndex { .word($0.index) == c.end })
                delta = grid.kept[end - 2].outputEnd - range.upperBound
            }
            return try #require(CutawayDrag.propose(handle: handle, original: range, delta: delta, grid: grid,
                                                    before: nil, after: nil, snapTargets: [], snapTolerance: 0))
        }
        func drag(_ id: String, _ handle: CutawayDrag.Handle) async throws {
            let command = handle == .body ? "cutaway-move" : "cutaway-trim"
            var expectedRange = ""
            var output: ClosedRange<Double> = 0...0
            try await step(command) { base, content in
                let p = try proposal(id, handle, content)
                expectedRange = CutawayList.describe(.word(p.startWord)) + "–" + CutawayList.describe(.word(p.endWord))
                output = p.output
                try await session.setCutawayRange(id: id, proposal: p, command: command, expected: base)
            }
            let item = try #require(try await listed(id))
            #expect(item.range == expectedRange)
            let start = try #require(item.outputStart), end = try #require(item.outputEnd)
            #expect(abs(start - output.lowerBound) < 1e-6 && abs(end - output.upperBound) < 1e-6)
        }

        // Cutaways: move + trim a motion piece, trim a video, swap a photo, crop, motion values, delete.
        try await drag(env.motion, .body)
        try await drag(env.motion, .end)
        let inBefore = await session.snapshot.project.cutaways.first { $0.id == env.video }?.params?["in"]?.doubleValue ?? 0
        try await drag(env.video, .start)
        let inAfter = await session.snapshot.project.cutaways.first { $0.id == env.video }?.params?["in"]?.doubleValue ?? 0
        #expect(inAfter > inBefore)

        try await step("cutaway-swap") { base, _ in
            try await session.swapCutawayAsset(id: env.photo, file: env.swapFile, expected: base)
        }
        #expect(try await listed(env.photo)?.asset == "assets/photo/\(env.swapFile.lastPathComponent)")

        try await step("cutaway-params") { base, _ in
            let crop: JSONValue = .object(["crop": .object(["x": .number(0.25), "y": .number(0.25), "w": .number(0.5), "h": .number(0.5)])])
            try await session.setCutawayParams(id: env.photo, params: crop, expected: base)
        }
        #expect(await session.content.timeline.cutaways.first { $0.id == env.photo }?.validCrop != nil)

        try await step("cutaway-params") { base, content in
            let c = try #require(content.inputs.project.cutaways.first { $0.id == env.motion })
            var params = c.params?.objectValue ?? [:]
            params["backdrop"] = .string("solid")
            try await session.setCutawayParams(id: env.motion, params: .object(params), expected: base)
        }
        #expect(await session.snapshot.project.cutaways.first { $0.id == env.motion }?.params?["backdrop"]?.stringValue == "solid")

        var valueKey = ""
        var newValue: JSONValue = .null
        try await step("cutaway-params") { base, content in
            let c = try #require(content.inputs.project.cutaways.first { $0.id == env.motion })
            var params = c.params?.objectValue ?? [:]
            var values = params["values"]?.objectValue ?? [:]
            valueKey = try #require(values.keys.sorted().first)
            let old = try #require(values[valueKey])
            newValue = old.doubleValue.map { .number($0 + 1) } ?? .string((old.stringValue ?? "") + "1")
            values[valueKey] = newValue
            params["values"] = .object(values)
            try await session.setCutawayParams(id: env.motion, params: .object(params), expected: base)
        }
        let stored = try env.store.load().cutaways.first { $0.id == env.motion }?.params?["values"]?[valueKey]
        #expect(stored?.doubleValue == newValue.doubleValue && stored?.stringValue == newValue.stringValue)

        try await step("cutaway remove") { base, _ in
            try await session.removeCutaway(id: env.spare, expected: base)
        }
        #expect(try await listed(env.spare) == nil)

        // Cut edge: pull an entry's trailing edge left past its last kept word.
        try await step("cut") { base, content in
            let words = try #require(content.inputs.words?.words)
            let kept = content.transcript.map(\.kept)
            let entry = try #require(content.map.entries.indices.last)
            let e = content.map.entries[entry]
            let last = try #require(words.indices.last { kept[$0] && (words[$0].start + words[$0].end) / 2 <= e.sourceOut })
            let delta = (words[last].start + words[last].end) / 2 - 0.01 - e.sourceOut
            let change = try #require(CutEdgeDrag.propose(entry: entry, edge: .trailing, delta: delta, map: content.map,
                                                          words: words, kept: kept, sourceId: content.sourceId))
            guard case .remove = change else { Issue.record("expected a removal"); return }
            try await session.applyCutEdge(change, wordsDigest: content.wordsDigest, expected: base)
        }

        // Captions: split a card, then merge the halves back.
        var splitCard = 0
        var cardCount = 0
        try await step("caption-split") { base, content in
            let cards = content.inputs.detailed.cards
            cardCount = cards.count
            let found = cards.indices.lazy.compactMap { i -> (Int, Int)? in
                guard let first = cards[i].firstWord, let last = cards[i].lastWord, first < last else { return nil }
                return ((first + 1)...last).first { ProjectSession.canSplit(card: i, beforeWord: $0, content: content) }
                    .map { (i, $0) }
            }.first
            let (card, word) = try #require(found, "no splittable caption card")
            splitCard = card
            try await session.splitCaption(card: card, beforeWord: word, wordsDigest: content.wordsDigest, expected: base)
        }
        #expect(try RenderInputs.load(projectDir: dir).detailed.cards.count == cardCount + 1)
        try await step("caption-merge") { base, content in
            try await session.mergeCaption(card: splitCard, wordsDigest: content.wordsDigest, expected: base)
        }
        #expect(try RenderInputs.load(projectDir: dir).detailed.cards.count == cardCount)

        // Word text.
        let n = env.word
        let original = try await env.wordText(eday, n)
        try await step("word-text") { base, content in
            try await session.setWordText(n, text: "Zanzibar", wordsDigest: content.wordsDigest, expected: base)
        }
        #expect(try await env.wordText(eday, n) == "Zanzibar")

        // Undo walks back through every edit, newest first.
        for (project, command) in before.reversed() {
            try await session.undo()
            #expect(await session.snapshot.project.sameContent(as: project), "undo of \(command)")
            if command == "word-text" { #expect(try await env.wordText(eday, n) == original) }
        }
        await session.close()
    }

    @Test func externalEdayEditBetweenDragStartAndCommitIsStale() async throws {
        let eday = try #require(builtEday(), "run swift build first")
        let env = try TimelineE2EProject.make(ignoreEnvironment: true)
        let session = try await ProjectSession.open(env.dir, watch: false)
        let base = EditBase(await session.snapshot)
        _ = try await env.eday(eday, ["cutaway", "remove", env.spare])
        let external = try Data(contentsOf: env.store.projectFile)
        let p = CutawayDrag.Proposal(startWord: 3, endWord: 9, output: 0...1)
        await #expect(throws: ProjectSession.staleEdit) {
            _ = try await session.setCutawayRange(id: env.motion, proposal: p, command: "cutaway-move", expected: base)
        }
        #expect(try Data(contentsOf: env.store.projectFile) == external)
    }

    @Test func handEditKeepingTheVersionIsStale() async throws {
        let env = try TimelineE2EProject.make(ignoreEnvironment: true)
        let session = try await ProjectSession.open(env.dir, watch: false)
        let base = EditBase(await session.snapshot)
        let text = try String(contentsOf: env.store.projectFile, encoding: .utf8)
        let edited = text.replacingOccurrences(of: "old.png", with: "hand.png")
        #expect(edited != text)
        try Data(edited.utf8).write(to: env.store.projectFile)
        await #expect(throws: ProjectSession.staleEdit) {
            _ = try await session.removeCutaway(id: env.spare, expected: base)
        }
        #expect(try Data(contentsOf: env.store.projectFile) == Data(edited.utf8))
    }
}

/// The project under test plus the ids of the cutaways the steps use.
struct TimelineE2EProject {
    var dir: URL
    var home: URL
    var motion: String
    var video: String
    var photo: String
    var spare: String
    var word: Int
    var swapFile: URL
    /// Owns the temp folders; they are deleted when it is released.
    var sandbox: Sandbox
    var store: ProjectStore { ProjectStore(directory: dir) }

    static func make(ignoreEnvironment: Bool = false) throws -> TimelineE2EProject {
        let sb = try Sandbox()
        let swap = sb.paths.home.appendingPathComponent("swap-\(UUID().uuidString.prefix(6)).png")
        try FileManager.default.createDirectory(at: sb.paths.home, withIntermediateDirectories: true)
        try writePNG(to: swap)
        if !ignoreEnvironment, let path = ProcessInfo.processInfo.environment["EDITDAY_E2E_PROJECT"] {
            let dir = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            try #require(dir.lastPathComponent != "sim-motion", "sim-motion is read-only; use a copy")
            return try onExisting(dir, sb: sb, swap: swap)
        }
        let dir = URL(fileURLWithPath: try sb.makeProject(name: "Timeline \(UUID().uuidString.prefix(6))").path)
        let words = (0..<60).map {
            Word(text: $0 % 10 == 9 ? "end." : "w\($0)", start: Double($0) * 0.5 + 0.05, end: Double($0) * 0.5 + 0.45)
        }
        try TranscriptFiles.write(WordTranscript(engine: "fake", source: "a", words: words),
                                  to: dir.appendingPathComponent(TranscriptFiles.wordsFile))
        let store = ProjectStore(directory: dir)
        try store.mutate(command: "test-setup") { p in
            p.sources.append(Source(id: "a", mediaId: "sha256:x", path: "media/a.mp4", role: .talent, duration: 30))
            p.cutaways = [
                Cutaway(id: "m1", start: .word(2), end: .word(12), kind: .init(rawValue: "motion"), asset: "assets/motion/recorded.mov",
                        params: .object(["template": .string("counter"), "values": .object(["to": .number(5)])])),
                Cutaway(id: "v1", start: .word(18), end: .word(27), kind: .init(rawValue: "video"), asset: "media/a.mp4",
                        params: .object(["in": .number(1)])),
                Cutaway(id: "p1", start: .word(33), end: .word(40), kind: .init(rawValue: "photo"), asset: "assets/photo/first.png"),
                Cutaway(id: "p2", start: .word(45), end: .word(50), kind: .init(rawValue: "photo"), asset: "assets/photo/old.png"),
            ]
            return "setup"
        }
        return TimelineE2EProject(dir: dir, home: sb.paths.home, motion: "m1", video: "v1", photo: "p1", spare: "p2",
                                  word: 14, swapFile: swap, sandbox: sb)
    }

    /// An existing project (a copy of sim-motion): uses its first motion piece and adds a video and two photos over
    /// free word ranges.
    static func onExisting(_ dir: URL, sb: Sandbox, swap: URL) throws -> TimelineE2EProject {
        let inputs = try RenderInputs.load(projectDir: dir)
        let motion = try #require(inputs.project.cutaways.first { $0.kind == .motion }?.id, "the project needs a motion cutaway")
        let grid = WordGrid(words: inputs.words?.words ?? [], map: inputs.detailed.map,
                            sourceId: inputs.words?.source ?? inputs.project.sources.first?.id ?? "")
        let taken = inputs.timeline.cutaways.map { ($0.outputStart, $0.outputEnd) }
        var windows: [(Int, Int)] = []
        var i = 0
        while windows.count < 3, i + 10 <= grid.kept.count {
            let w = grid.kept[i..<(i + 10)]
            let lo = w[i].outputStart, hi = w[i + 9].outputEnd
            if hi - lo > 1.5, !taken.contains(where: { $0.0 < hi && $0.1 > lo }) {
                windows.append((w[i].index, w[i + 9].index))
                i += 10
            } else { i += 1 }
        }
        try #require(windows.count == 3, "no free word ranges for the test cutaways")
        // The source media may be a link out of the project; cutaway assets must be inside it, so clone it in.
        let source = dir.appendingPathComponent(try #require(inputs.project.sources.first).path).resolvingSymlinksInPath()
        let media = "assets/video/e2e.\(source.pathExtension)"
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets/video"), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(media).path) {
            try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(media))
        }
        let tag = String(UUID().uuidString.prefix(4)).lowercased()
        let ids = ["e2e-v-\(tag)", "e2e-p-\(tag)", "e2e-s-\(tag)"]
        let photoDir = dir.appendingPathComponent("assets/photo", isDirectory: true)
        try FileManager.default.createDirectory(at: photoDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: photoDir.appendingPathComponent("e2e.png").path) {
            try writePNG(to: photoDir.appendingPathComponent("e2e.png"))
        }
        try ProjectStore(directory: dir).mutate(command: "e2e-setup") { p in
            p.cutaways += [
                Cutaway(id: ids[0], start: .word(windows[0].0), end: .word(windows[0].1), kind: .init(rawValue: "video"),
                        asset: media, params: .object(["in": .number(1)])),
                Cutaway(id: ids[1], start: .word(windows[1].0), end: .word(windows[1].1), kind: .init(rawValue: "photo"),
                        asset: "assets/photo/e2e.png"),
                Cutaway(id: ids[2], start: .word(windows[2].0), end: .word(windows[2].1), kind: .init(rawValue: "photo"),
                        asset: "assets/photo/e2e.png"),
            ]
            return "e2e cutaways"
        }
        return TimelineE2EProject(dir: dir, home: sb.paths.home, motion: motion, video: ids[0], photo: ids[1], spare: ids[2],
                                  word: grid.kept[min(95, grid.kept.count - 1)].index, swapFile: swap, sandbox: sb)
    }

    static func writePNG(to url: URL, width: Int = 9, height: Int = 16) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    /// Runs `eday … --project <dir>` and returns its stdout. Output goes to a temp file, so large JSON cannot fill a pipe.
    func eday(_ exe: URL, _ args: [String]) async throws -> Data {
        let outURL = sandbox.paths.home.appendingPathComponent("eday-out-\(UUID().uuidString)")
        try Data().write(to: outURL)
        let out = try FileHandle(forWritingTo: outURL)
        defer {
            try? out.close()
            try? FileManager.default.removeItem(at: outURL)
        }
        let p = Process()
        p.executableURL = exe
        p.arguments = args + ["--project", dir.path]
        var env = ProcessInfo.processInfo.environment
        env["EDITDAY_HOME"] = home.path
        p.environment = env
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch {
                p.terminationHandler = nil
                c.resume(throwing: error)
            }
        }
        try #require(status == 0, "eday \(args.joined(separator: " ")) failed")
        return try Data(contentsOf: outURL)
    }

    func edayJSON<T: Decodable>(_ exe: URL, _ args: [String], as type: T.Type) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await eday(exe, args))
    }

    func wordText(_ exe: URL, _ index: Int) async throws -> String? {
        let summary = try await edayJSON(exe, ["transcript", "--from", "\(index)", "--to", "\(index)", "--json"],
                                       as: TranscriptViewSummary.self)
        return summary.words.first { $0.index == index }?.text
    }
}
