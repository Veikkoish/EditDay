import CoreGraphics
import EditDayCore
import Foundation
import ImageIO
import Testing
@testable import EditDayPipeline

struct AgentEditsTests {
    static func picture(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("sheet.png")
        let context = try #require(CGContext(data: nil, width: 90, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(out))
        return url
    }

    static func fields(_ list: String...) throws -> [AgentField] {
        var out: [AgentField] = []
        for text in list { out.append(try AgentField(text)) }
        return out
    }

    /// A photo at output 1–2 s, showing its media from 0.5 s.
    private func photo(_ f: SessionFixture, _ edits: AgentEdits) async throws -> String {
        let made = try await edits.addCutaway(file: Self.picture(in: f.dir), at: 1, lane: 0, mediaIn: 0.5, duration: 1, name: "Coil\nsheet ")
        return try #require(made.id)
    }

    private func clip(_ f: SessionFixture, _ id: String) throws -> Cutaway {
        try #require(f.store.load().cutaways.first { $0.id == id })
    }

    @Test func badTimesAreRefusedAndTheRealStartIsReported() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir), file = try Self.picture(in: f.dir)
        for time in [Double.nan, .infinity, -.infinity] {
            await #expect(throws: PipelineError.self) { _ = try await edits.addText("hi", preset: "Title", at: time) }
            await #expect(throws: PipelineError.self) {
                _ = try await edits.addCutaway(file: file, at: time, lane: 0, mediaIn: 0, duration: 1, name: nil)
            }
        }
        #expect(try f.store.load().cutaways.isEmpty)
        let made = try await edits.addCutaway(file: file, at: 1e6, lane: 0, mediaIn: 0, duration: 1, name: nil)
        let id = try #require(made.id), start = try #require(clip(f, id).manualRange).lowerBound
        #expect(start < 60 && made.lines.first?.contains(String(format: "at %.2f s", start)) == true)
    }

    @Test func aPictureCanLieOverAGap() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        try f.store.mutate(command: "gap") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1, outputStart: 0), Cut(id: "c2", source: "a", in: 2, out: 3, outputStart: 4)]
            return "gap"
        }
        let made = try await edits.addCutaway(file: Self.picture(in: f.dir), at: 2, lane: 0, mediaIn: 0, duration: 1, name: nil)
        let id = try #require(made.id)
        #expect(try clip(f, id).manualRange == 2...3)
    }

    @Test func cameraMarksAndPlacementUseTimelineSeconds() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let id = try await photo(f, edits)
        #expect(try clip(f, id).manualRange == 1...2 && clip(f, id).mediaOffset == 0.5 && clip(f, id).title == "Coil sheet")

        _ = try await edits.camera(id, stops: [["time": 1, "hold": 0.2, "x": 0.2, "y": 0.8, "zoom": 3], ["time": 1.6, "x": 0.7, "y": 0.3, "zoom": 2, "rotation": 1.5]])
        let keys = try #require(try clip(f, id).camera)
        #expect(keys.count == 3 && abs(keys[0].time - 0.5) < 1e-9 && abs(keys[2].time - 1.1) < 1e-9 && keys[2].view.rotation == 1.5)

        _ = try await edits.highlights(id, marks: [["x": 0.1, "y": 0.7, "w": 0.2, "h": 0.2, "time": 1.2, "until": 1.8, "color": "#FF0000"]], adding: false)
        _ = try await edits.highlights(id, marks: [["shape": "box", "x": 0.4, "y": 0.4, "w": 0.2, "h": 0.2, "time": 1.4]], adding: true)
        let marks = try #require(try clip(f, id).highlights)
        #expect(marks.map(\.id) == ["h1", "h2"] && abs(marks[0].start - 0.7) < 1e-9 && abs((marks[0].end ?? 0) - 1.3) < 1e-9)
        _ = try await edits.removeHighlight(id, mark: "h1")
        #expect(try clip(f, id).highlights?.map(\.id) == ["h2"])

        _ = try await edits.camera(id, preset: "pushIn")
        #expect(try clip(f, id).camera == CameraPreset.pushIn.keys(over: 0.5...1.5))
        _ = try await edits.camera(id, stops: [])
        #expect(try clip(f, id).camera == nil)

        await #expect(throws: PipelineError.self) { try await edits.camera(id, preset: "spin") }
        await #expect(throws: PipelineError.self) { try await edits.camera(id, stops: [["time": 9]]) }
        // A number in quotes used to count as the default, so the edit landed somewhere else without a word.
        await #expect(throws: PipelineError.user("x must be a number")) { try await edits.camera(id, stops: [["time": 1.5, "x": "0.2"]]) }
        await #expect(throws: PipelineError.user("scale must be a number")) { try await edits.keyframes(id, keys: [["time": 1.5, "scale": "2"]]) }
        #expect(try await edits.highlights(id, marks: [], adding: true).lines.contains { $0.hasPrefix("no marks added") })
        await #expect(throws: PipelineError.self) {
            try await edits.highlights(id, marks: [["x": 0.1, "y": 0.1, "w": 0.1, "h": 0.1, "time": 1.6, "colour": "#FF0000"]], adding: true)
        }
        await #expect(throws: PipelineError.self) { try await edits.extractAudio(from: "nothing", options: .init()) }
    }

    /// These were saved in silence: a sound nobody hears, and a mix that stopped every later render.
    @Test(.enabled(if: hasFFmpeg)) func soundThatCannotPlayIsRefused() async throws {
        let f = try SessionFixture(video: true), edits = AgentEdits(projectDir: f.dir)
        let sound = f.dir.appendingPathComponent("media/a.mp4"), before = try f.store.load()
        let end = try await TimelineReport.load(projectDir: f.dir).duration
        for time in [-1, end, end + 100, .nan, 1e300] {
            await #expect(throws: PipelineError.self) { try await edits.importAudio(sound, reference: nil, at: time) }
        }
        await #expect(throws: PipelineError.self) { try await edits.frame(at: end + 1) }
        #expect(try f.store.load() == before)
        _ = try await edits.importAudio(sound, reference: nil, at: 0.5)
        let mix = try await edits.mix(), track = try #require(mix.tracks.first)
        for asset in ["", "/etc/hosts", "../x.wav", "assets/gone.wav", "assets"] {
            var bad = mix
            var moved = ProjectAudioTrack(id: track.id, name: track.name, asset: asset, referenceSource: nil, offset: track.offset)
            moved.sourceDuration = track.sourceDuration
            bad.tracks = [moved]
            await #expect(throws: PipelineError.self) { try await edits.setMix(JSONValue(encoding: bad)) }
        }
        var twice = mix
        twice.tracks.append(track)
        await #expect(throws: PipelineError.self) { try await edits.setMix(JSONValue(encoding: twice)) }
        // A sound that went missing by itself does not stop other changes.
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(track.asset))
        var quieter = mix
        quieter.tracks[0].level.gainDB = -6
        _ = try await edits.setMix(JSONValue(encoding: quieter))
        #expect(try f.store.load().audioMix?.tracks.first?.level.gainDB == -6)
    }

    @Test func setChangesManyThingsInOneUndoStep() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let id = try await photo(f, edits)
        let two: JSONValue = [["x": 0.1, "y": 0.1, "w": 0.2, "h": 0.2, "time": 1], ["x": 0.5, "y": 0.5, "w": 0.2, "h": 0.2, "time": 1]]
        let before = try await edits.highlights(id, marks: two, adding: false).version
        let result = try await edits.set(id, Self.fields("h2.width=0.02", "h2.start=1.5", "marks.color=#00FF00", "name=Coils", "scale=0.5", "fadeIn=0.2"))
        #expect(result.version == before + 1)
        let c = try clip(f, id), marks = try #require(c.highlights)
        #expect(marks[0].width == 0.01 && marks[1].width == 0.02 && marks.allSatisfy { $0.color == "#00FF00" })
        #expect(abs(marks[1].start - 1) < 1e-9 && c.name == "Coils" && c.transform?.scale == 0.5 && c.fades?.fadeIn == 0.2)

        _ = try await edits.set(id, Self.fields("start=0.5", "end=1.3", "lane=G2"))
        #expect(try clip(f, id).manualRange == 0.5...1.3 && clip(f, id).lane == 1 && clip(f, id).mediaOffset == 0.5)

        let version = try f.store.load().version
        for bad in ["h9.width=0.02", "h1.width=5", "h1.glow=1", "width=2", "values.a=1", "lane=G7", "sound=on", "scale=40", "h1.color=red"] {
            await #expect(throws: PipelineError.self, "\(bad)") { try await edits.set(id, Self.fields(bad)) }
        }
        await #expect(throws: PipelineError.self) { try await edits.set(id, Self.fields("start=1", "h1.start=1.2")) }
        #expect(try f.store.load().version == version)
        // The same values again are not a new version.
        #expect(try await edits.set(id, Self.fields("name=Coils")).version == version)
    }

    /// The agent sees what is switched off, where it is, and can switch it on.
    @Test func hiddenItemsAreToldAndSwitched() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir), id = try await photo(f, edits)
        func item(_ id: String) async throws -> TimelineItem {
            try #require(try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == id })
        }
        let clip = try #require(try await TimelineReport.load(projectDir: f.dir).items.first { $0.kind == "clip" }).id
        #expect(try await item(id).settings["hidden"] == nil)
        #expect(try await item(clip).settings["hidden"] == nil)
        _ = try await edits.set(id, Self.fields("hidden=on"))
        _ = try await edits.set(clip, Self.fields("hidden=on"))
        for (id, start) in [(id, 1.0), (clip, 0)] {
            let hidden = try await item(id)
            #expect(hidden.settings["hidden"] == .bool(true) && hidden.start == start && !hidden.line.contains("not shown"))
            #expect(hidden.settingsLine?.contains("hidden=on") == true)
        }
        // No other key is taken for a V1 clip along with it, and only on or off.
        await #expect(throws: PipelineError.self) { _ = try await edits.set(clip, Self.fields("hidden=off", "h1.width=0.1")) }
        await #expect(throws: PipelineError.self) { _ = try await edits.set(clip, Self.fields("hidden=maybe")) }
        _ = try await edits.set(id, Self.fields("hidden=off"))
        _ = try await edits.set(clip, Self.fields("hidden=off"))
        #expect(try await item(id).settings["hidden"] == nil)
        #expect(try await item(clip).settings["hidden"] == nil)
        #expect(try await edits.set(clip, Self.fields("hidden=off")).lines == ["\(clip) already has those values; nothing changed"])
        // A whole track is switched in the app, so it reads differently.
        var rows = EditorTrackState()
        (rows.hidden, rows.pictureHidden) = ([0], true)
        try rows.save(directory: f.dir)
        #expect(try await item(id).settings["hidden"] == .string("with its track"))
        #expect(try await item(id).start == 1)
        #expect(try await item(clip).settings["hidden"] == .string("with its track"))
    }

    @Test func editsForAnOlderVersionAreRefused() async throws {
        let f = try SessionFixture()
        let seen = try f.store.load().version
        _ = try await AgentEdits(projectDir: f.dir, atVersion: seen).words(2...2, keep: false)
        #expect(try !f.store.load().cuts.isEmpty)
        await #expect(throws: PipelineError.self) { try await AgentEdits(projectDir: f.dir, atVersion: seen).words(2...2, keep: true) }
        _ = try await AgentEdits(projectDir: f.dir).undo()
        #expect(try f.store.load().cuts.isEmpty)
    }

    @Test func keyframesBlockAStaticTransform() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        let id = try await photo(f, edits)
        _ = try await edits.keyframes(id, keys: [["time": 1, "opacity": 0, "interpolation": "linear"], ["time": 1.5, "x": 0.2, "scale": 1.2]])
        let keys = try #require(try clip(f, id).transformKeyframes)
        #expect(keys.count == 2 && abs(keys[0].time - 0.5) < 1e-9 && keys[1].transform.scale == 1.2)
        await #expect(throws: PipelineError.self) { try await edits.set(id, Self.fields("x=0.1")) }
        _ = try await edits.keyframes(id, keys: [])
        _ = try await edits.set(id, Self.fields("x=0.1"))
        #expect(try clip(f, id).transform?.x == 0.1)
    }

    @Test func aV1ClipTakesAZoomInTimelineSeconds() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        try f.store.mutate(command: "test") { p in
            var fast = Cut(id: "c2", source: "a", in: 1.5, out: 2.5)
            fast.speed = 2
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1), fast]
            return "cuts"
        }
        _ = try await edits.keyframes("V1:c2", keys: [["time": 1, "scale": 1, "interpolation": "linear"], ["time": 1.5, "scale": 1.2]])
        let cut = try #require(try f.store.load().cuts.last)
        let keys = try #require(cut.zoomKeyframes)
        #expect(keys.count == 2 && abs(keys[0].sourceTime - 1.5) < 1e-6 && abs(keys[1].sourceTime - 2.5) < 1e-6)
        #expect(keys[0].interpolation == .linear && abs(ZoomKeyframe.scale(at: 2, keys: keys) - 1.1) < 1e-6)
        let content = try SessionContent.load(project: try f.store.load(), projectDir: f.dir)
        #expect(TimelineReport.make(content: content, version: 1, projectDir: f.dir).items.first { $0.id == "V1:c2" }?.settings["zoom"]?.stringValue == "1× at 1.00 linear, 1.2× at 1.50")
        await #expect(throws: PipelineError.self) { try await edits.keyframes("V1:c2", keys: [["time": 0.2, "scale": 1.1]]) }
        await #expect(throws: PipelineError.self) { try await edits.keyframes("V1:c2", keys: [["time": 1, "scale": 0.5]]) }
        await #expect(throws: PipelineError.self) { try await edits.keyframes("V1:c2", keys: [["time": 1, "x": 0.1]]) }
        await #expect(throws: PipelineError.self) { try await edits.keyframes("V1:c9", keys: []) }
        _ = try await edits.keyframes("V1:c2", keys: [])
        #expect(try f.store.load().cuts.last?.zoomKeyframes == nil)
    }

    @Test func v1ClipsAndOverlaysWithTheSameIdAreToldApart() throws {
        let f = try SessionFixture()
        var project = try f.store.load()
        project.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2)]
        project.cutaways = [Cutaway(id: "c1", start: .t(0), end: .t(1), kind: .video, asset: "media/a.mp4")]
        let content = try SessionContent.load(project: project, projectDir: f.dir)
        let state = EditorUIState(project: f.dir.path, time: 0, selected: [.init(.picture("c1"))])
        let report = HereReport.make(state: state, content: content, version: 1, projectDir: f.dir)
        #expect(report.items.map(\.id) == ["V1:c1"] && report.items.first?.kind == "clip")
        #expect(try AgentEdits.audioSource("c1", project: project) == .clip(.graphic("c1")))
        #expect(try AgentEdits.audioSource("V1:c1", project: project) == .clip(.picture("c1")))
    }

    // MARK: - Motion graphics

    static let page = """
        <html><script type="application/json" id="ed-settings">
        {"lineWidth": {"type": "number", "title": "Line width", "default": 8, "minimum": 1, "maximum": 40},
         "label": {"type": "string", "default": "Coil"}}
        </script><script>window.ed = {render(t) {}}</script></html>
        """

    @Test func graphicSettingsAreEditedAndRenderedTogether() async throws {
        let f = try SessionFixture()
        let html = f.sb.root.appendingPathComponent("coils.html")
        try Self.page.write(to: html, atomically: true, encoding: .utf8)
        let renderer = FakeMotionRenderer()
        let pipeline = MotionPipeline(renderer: renderer, templatesDirectory: MotionPipeline().templatesDirectory)
        let added = try await pipeline.add(.init(html: html.path, at: 1, duration: 2, lane: 1, name: "Coil circles"),
                                           paths: f.sb.paths, projectDir: f.dir)
        let first = try clip(f, added.id)
        #expect(first.title == "Coil circles" && first.lane == 1 && first.manualRange == 1...3)
        #expect(renderer.specs.withLock { $0.last?.values["lineWidth"]?.doubleValue } == 8)

        var edits = AgentEdits(projectDir: f.dir)
        edits.motion = pipeline
        let result = try await edits.set(added.id, Self.fields("values.lineWidth=12", "values.label=42"))
        #expect(result.version == added.version + 1)
        let changed = try clip(f, added.id)
        #expect(changed.asset != first.asset && changed.params?["values"]?["label"] == .string("42"))
        #expect(FileManager.default.fileExists(atPath: f.dir.appendingPathComponent(try #require(changed.asset)).path))
        #expect(renderer.specs.withLock { $0.last?.values["lineWidth"]?.doubleValue } == 12)

        for bad in ["values.lineWidth=90", "values.lineWidth=thick", "values.glow=1", "h1.width=0.02"] {
            await #expect(throws: PipelineError.self, "\(bad)") { try await edits.set(added.id, Self.fields(bad)) }
        }
        // Renaming keeps the render; an empty value restores the default.
        let count = renderer.count
        _ = try await edits.set(added.id, Self.fields("name=Rings"))
        #expect(renderer.count == count)
        _ = try await edits.set(added.id, Self.fields("values.lineWidth=", "values.label="))
        #expect(try clip(f, added.id).asset == first.asset)
    }

    @Test func aFailedRenderChangesNothing() async throws {
        let f = try SessionFixture()
        let templates = MotionPipeline().templatesDirectory
        let added = try await MotionPipeline(renderer: FakeMotionRenderer(), templatesDirectory: templates)
            .add(.init(template: "text-card", at: 1, duration: 1, values: #"{"text":"Hi"}"#), paths: f.sb.paths, projectDir: f.dir)
        var edits = AgentEdits(projectDir: f.dir)
        edits.motion = MotionPipeline(renderer: FakeMotionRenderer(failure: .page("broken")), templatesDirectory: templates)
        await #expect(throws: PipelineError.self) { try await edits.set(added.id, Self.fields("values.text=Bye")) }
        #expect(try f.store.load().version == added.version)
    }

    // MARK: - Here

    @Test func hereShowsTheSelectionOrWhatIsUnderThePlayhead() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir), paths = f.sb.paths
        let id = try await photo(f, edits)
        let two: JSONValue = [["x": 0.1, "y": 0.1, "w": 0.2, "h": 0.2, "time": 1.2], ["x": 0.5, "y": 0.5, "w": 0.2, "h": 0.2, "time": 1.8]]
        _ = try await edits.highlights(id, marks: two, adding: false)
        #expect(try await HereReport.load(paths: paths) == nil)

        var state = EditorUIState(project: f.dir.path, time: 1.5, selected: [.init(.graphic(id))], mark: .init(clip: id, id: "h2"))
        try state.save(paths: paths)
        let selected = try #require(try await HereReport.load(paths: paths))
        #expect(selected.isSelection && selected.items.map(\.id) == [id] && selected.mark == "h2")
        let text = selected.humanLines.joined(separator: "\n")
        #expect(text.contains("\"Coil sheet\" id=\(id) photo G1 1.0") && text.contains("selected mark h2: ellipse width=0.01"))

        // Nothing selected: the top graphic first, with only the marks on screen now.
        state.selected = []
        state.mark = nil
        try state.save(paths: paths)
        let pointed = try #require(try await HereReport.load(paths: paths))
        #expect(!pointed.isSelection && pointed.items.first?.id == id && pointed.items.contains { $0.lane == "V1" })
        let lines = pointed.humanLines
        #expect(lines.contains { $0.contains("mark h1:") } && !lines.contains { $0.contains("mark h2:") })

        // "This" is something on screen: a graphic that is off, or its track, is not meant unless it is selected. The V1 clip is
        // still told, as it explains the black.
        let clip = try #require(pointed.items.first { $0.lane == "V1" }).id
        _ = try await edits.set(clip, Self.fields("hidden=on"))
        func here() async throws -> [String] { try #require(try await HereReport.load(paths: paths)).items.map(\.id) }
        _ = try await edits.set(id, Self.fields("hidden=on"))
        #expect(try await !here().contains(id))
        #expect(try await here().contains(clip))
        state.selected = [.init(.graphic(id))]
        try state.save(paths: paths)
        #expect(try await here() == [id])
        state.selected = []
        try state.save(paths: paths)
        _ = try await edits.set(id, Self.fields("hidden=off"))
        #expect(try await here().first == id)
        var rows = EditorTrackState()
        rows.hidden = [0]
        try rows.save(directory: f.dir)
        #expect(try await !here().contains(id))
        rows.hidden = []
        try rows.save(directory: f.dir)

        // The open Colors panel says what it grades.
        #expect(!lines.contains { $0.contains("Colors panel") })
        state.grading = ["video"]
        try state.save(paths: paths)
        #expect(try await HereReport.load(paths: paths)?.humanLines.contains { $0.contains("Colors panel open, grading: video") } == true)

        // A deleted clip, or an app that is gone, is not reported.
        state.selected = [.init(.graphic("gone"))]
        try state.save(paths: paths)
        #expect(try await HereReport.load(paths: paths)?.isSelection == false)
        state.pid = 0
        try state.save(paths: paths)
        #expect(try await HereReport.load(paths: paths) == nil)
    }
}

private extension JSONValue {
    init(encoding value: some Encodable) throws { self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value)) }
}
