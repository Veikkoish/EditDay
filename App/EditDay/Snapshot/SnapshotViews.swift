import EditDayServices
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Fixed-size, non-scrolling compositions of the app's views for `--snapshot`.
enum SnapshotKind: String, CaseIterable {
    case quickStart = "quick-start"
    case setup
    case settings
    case errorToast = "error-toast"
    case timelineZoom = "timeline-zoom"
    case mainSmall = "main-small"
    case main, transcript, activity, usage, timeline
    case phoneTikTok = "phone-tiktok"
    case phoneReels = "phone-reels"
    case phoneShorts = "phone-shorts"
    case phoneRaw = "phone-raw"
    case publish
    case shortcuts
    case style
    case publishInstagram = "publish-instagram"
    case publishTikTok = "publish-tiktok"
    case windowMin = "window-min"
    case windowFull = "window-full"
    case timelineTall = "timeline-tall"
    case audio
    case timelineAudio = "timeline-audio"
    case text
    case textEdit = "text-edit"
    /// A Lower third text card added at `--time` on a scratch copy and rendered, shown on the phone preview.
    case phoneText = "phone-text"

    @MainActor
    func makeView(projectDir: URL, time: Double? = nil, select: String? = nil,
                  preset: String? = nil) async throws -> AnyView {
        let paths = EditDayPaths()
        let sampleAudio = self == .audio || self == .timelineAudio
        let dir = preset == nil && !sampleAudio && self != .phoneText ? projectDir : try Self.scratchCopy(of: projectDir)
        if sampleAudio { try Self.addSampleAudio(to: dir) }
        if self == .phoneText { try Self.detachAssets(of: dir) }
        let model = try await ProjectModel.open(dir, paths: paths, live: false)
        if sampleAudio { try await Self.commitSampleMix(model); await ImportedAudioLane.preload(model: model) }
        if let preset {
            let base = model.base
            guard await model.commit({ s throws(PipelineError) in
                try await s.setCaptionStyle(CaptionStyleEdit(preset: preset), base: base)
            }) else { throw PipelineError.user(model.errorMessage ?? "--preset \(preset) failed") }
        }
        switch self {
        case .textEdit:
            guard let preset = TextCardPreset.all.first(where: { $0.name == "Quote" }) else { throw PipelineError.user("Missing text preset") }
            var card = Cutaway(id: "draft", start: .t(0), end: .t(3), kind: .motion,
                               params: preset.params(text: "One clear idea at a time."))
            card.manualRange = 0...min(3, model.content.duration)
            let image = try await TextCardPreview.image(cutaway: card, params: preset.params(text: "One clear idea at a time."),
                                                       inputs: model.content.inputs, projectDir: dir)
            return AnyView(TextCardEditor(model: model, edit: TextCardEdit(cutaway: card, base: model.base),
                                          still: true, initialPreview: image))
        case .quickStart:
            return AnyView(QuickStartGuide(dismiss: {}).padding(24).frame(width: 440, height: 320))
        case .setup:
            return AnyView(SetupDefaultsView())
        case .settings:
            return AnyView(SettingsView(paths: paths, snapshot: true))
        case .errorToast:
            return AnyView(ErrorToast(message: "Could not save your edit. The project is busy; try again.", dismiss: {})
                .padding(24).frame(width: 430, height: 240))
        case .audio:
            model.bottomTab = .audio
            return AnyView(AudioSnapshot(model: model).frame(width: 420, height: 560))
        case .text:
            model.bottomTab = .text
            return AnyView(VStack(spacing: 0) {
                HStack { SegmentedBar(options: BottomTab.allCases, selection: .constant(BottomTab.text)) { $0.rawValue }; Spacer() }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                Divider()
                TextPanel(model: model, still: true)
            }.frame(width: 420, height: 360))
        case .phoneText:
            let at = stillTime(model, time), base = model.base
            guard let preset = TextCardPreset.all.first(where: { $0.name == "Lower third" }),
                  await model.commit({ s throws(PipelineError) in
                      _ = try await s.addTextCard(preset, text: "Veikko Kurki · host", at: at, expected: base)
                      return await s.snapshot
                  }),
                  let id = model.content.inputs.project.cutaways.last?.id
            else { throw PipelineError.user(model.errorMessage ?? "phone-text: could not add the card") }
            _ = try await MotionPipeline().prepare(projectDir: dir, id: id)
            let fresh = try await ProjectModel.open(dir, paths: paths, live: false)
            return try await phone(fresh, .reels, time: at + 1)
        case .timelineAudio:
            return try await timeline(model, time: time, select: select)
        case .style:
            return AnyView(StyleInspector(model: model, still: true).frame(width: 340, height: 640))
        case .shortcuts:
            return AnyView(ShortcutSheet().frame(width: 640))
        case .publish:
            let publish = PublishModel(directory: projectDir, paths: paths, frozen: .disconnected)
            return AnyView(PublishYouTubeView(model: publish, still: true).padding(20).frame(width: 460, height: 420))
        case .publishInstagram:
            let publish = InstagramPublishModel(directory: projectDir, paths: paths, frozen: .disconnected)
            return AnyView(PublishInstagramView(model: publish, still: true).padding(20).frame(width: 460, height: 420))
        case .publishTikTok:
            let publish = TikTokPublishModel(directory: projectDir, paths: paths, frozen: .disconnected)
            return AnyView(PublishTikTokView(model: publish, still: true).padding(20).frame(width: 460, height: 420))
        case .phoneTikTok: return try await phone(model, .tiktok, time: time)
        case .phoneReels: return try await phone(model, .reels, time: time)
        case .phoneShorts: return try await phone(model, .shorts, time: time)
        case .phoneRaw: return try await phone(model, .raw, time: time)
        case .transcript:
            model.selection = sampleSelection(model)
            return AnyView(BottomPanel(model: model, scrollable: false).frame(width: 900, height: 560))
        case .activity:
            return AnyView(StatusCenter.snapshot(tab: .activity) {
                ActivityFeed(entries: model.activity, scrollable: false)
            }.frame(width: 340, height: 900))
        case .usage:
            let report = try await usage(paths)
            return AnyView(StatusCenter.snapshot(tab: .usage) {
                UsagePanel(paths: paths, preloaded: report)
            }.frame(width: 340, height: 460))
        case .timeline, .timelineZoom:
            return try await timeline(model, time: time, select: select)
        case .main, .mainSmall:
            return try await main(model, paths: paths, time: time)
        case .windowMin:
            return try await window(model, paths: paths, size: (EditorLayout.minWindowWidth, EditorLayout.minWindowHeight),
                                    libraryOpen: false, tall: false, time: time)
        case .windowFull:
            return try await window(model, paths: paths, size: (1512, 945), libraryOpen: true, tall: false, time: time)
        case .timelineTall:
            return try await window(model, paths: paths, size: (1280, 800), libraryOpen: false, tall: true, time: time)
        }
    }

    /// A real `assets` folder in a scratch copy (its children stay symlinks), so renders land in the copy only.
    private static func detachAssets(of dir: URL) throws {
        let fm = FileManager.default
        let assets = dir.appendingPathComponent("assets")
        let original = try? fm.destinationOfSymbolicLink(atPath: assets.path)
        if original != nil { try fm.removeItem(at: assets) }
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        for name in (original.flatMap { try? fm.contentsOfDirectory(atPath: $0) }) ?? [] {
            try fm.createSymbolicLink(at: assets.appendingPathComponent(name),
                                      withDestinationURL: URL(fileURLWithPath: original!).appendingPathComponent(name))
        }
    }

    /// Two short synthetic tracks under a real `assets/audio` of the scratch copy (the original stays untouched).
    private static func addSampleAudio(to dir: URL) throws {
        let fm = FileManager.default
        let assets = dir.appendingPathComponent("assets")
        let original = try? fm.destinationOfSymbolicLink(atPath: assets.path)
        if original != nil {
            try fm.removeItem(at: assets)
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: original!)) ?? [] where name != "audio" {
                try fm.createSymbolicLink(at: assets.appendingPathComponent(name),
                                          withDestinationURL: URL(fileURLWithPath: original!).appendingPathComponent(name))
            }
        }
        let audio = assets.appendingPathComponent("audio")
        try fm.createDirectory(at: audio, withIntermediateDirectories: true)
        for (name, hz, seconds) in [("bed.wav", 220.0, 20.0), ("voice.wav", 440.0, 12.0)] {
            let rate = 16_000
            var pcm = Data()
            for i in 0..<Int(seconds * Double(rate)) {
                let t = Double(i) / Double(rate)
                let envelope = 0.15 + 0.85 * abs(sin(t * 2.3)) * abs(sin(t * 0.7 + 1))
                var sample = Int16(20_000 * envelope * sin(2 * .pi * hz * t)).littleEndian
                withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            }
            var data = Data()
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); data.append(contentsOf: Array("WAVE".utf8))
            data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
            data.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count)); data.append(pcm)
            try data.write(to: audio.appendingPathComponent(name))
        }
    }

    @MainActor
    private static func commitSampleMix(_ model: ProjectModel) async throws {
        var mix = ProjectAudio()
        mix.tracks = [
            ProjectAudioTrack(id: UUID(), name: "Calm Day (Ada).wav", asset: "assets/audio/bed.wav", referenceSource: nil, offset: 0),
            ProjectAudioTrack(id: UUID(), name: "Mic.wav", asset: "assets/audio/voice.wav", referenceSource: nil, offset: 1.5),
        ]
        mix.tracks[0].level.gainDB = -18
        mix.tracks[1].level.muted = true
        let value = mix, base = model.base
        guard await model.commit({ s throws(PipelineError) in try await s.setAudioMix(value, expected: base) }) else {
            throw PipelineError.user(model.errorMessage ?? "sample audio failed")
        }
    }

    /// A throwaway project dir: `project.json` and `derived/` copied, media and other folders linked, no history.
    private static func scratchCopy(of source: URL) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("editday-snapshot-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: source.path) where name != ".history" && name != ".lock" {
            let from = source.appendingPathComponent(name), to = dir.appendingPathComponent(name)
            if name == "project.json" || name == "derived" {
                try fm.copyItem(at: from, to: to)
            } else {
                try fm.createSymbolicLink(at: to, withDestinationURL: from)
            }
        }
        return dir
    }

    @MainActor
    private func timeline(_ model: ProjectModel, time: Double?, select: String?) async throws -> AnyView {
        // `--select a,b,c`: the first plain, the rest ⌘-toggled into a multi-selection.
        for (n, item) in (select?.split(separator: ",").map(String.init) ?? []).enumerated() {
            let target: PrecisionTarget
            if item.hasPrefix("card:"), let c = Int(item.dropFirst(5)),
               let found = model.content.captions.first(where: { $0.card == c }) {
                target = .caption(model.content.timeline.captions[found.id].id)
            } else if item.hasPrefix("picture:"), let i = Int(item.dropFirst(8)), model.content.map.entries.indices.contains(i) {
                target = .picture(model.content.map.entries[i].cutID)
            } else if model.timeline.blocks.contains(where: { $0.id == item }) {
                target = .graphic(item)
            } else {
                throw PipelineError.user("--select: no cutaway, picture:N or caption card '\(item)'")
            }
            if n == 0 { model.timeline.selected = target } else { model.timeline.selection.toggle(target) }
        }
        model.inspectorTab = .selection
        await model.timeline.loadMotionStatus()
        let t = stillTime(model, time)
        await LinkedWaveformView.preload(timeline: model.content.timeline, projectDir: model.directory)
        if self == .timelineZoom {
            model.timeline.width = 1035
            let scale = model.content.timeline.fps * 30
            model.timeline.viewport = TimelineViewport(duration: model.content.duration, pixelsPerSecond: scale,
                                                       origin: max(0, t - 517 / scale))
        }
        let templates = MotionPipeline().templates()
        return AnyView(
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    TransportBar(playback: model.playback, still: (t, model.content.duration))
                    Divider()
                    TimelinePanel(model: model, still: t)
                    Spacer(minLength: 0)
                }
                .frame(width: 1079)
                Divider()
                InspectorView.snapshot(tab: .selection) {
                    SelectionInspector(model: model, still: true)
                }
                .frame(width: 320)
            }
            .environment(\.snapshotTemplates, templates)
            .frame(width: 1400, height: 420, alignment: .top)
        )
    }

    private func usage(_ paths: EditDayPaths) async throws -> UsageReportSummary {
        try await Task.detached { try UsageReport(paths: paths).run() }.value
    }

    @MainActor
    private func sampleSelection(_ model: ProjectModel) -> ClosedRange<Int>? {
        let kept = model.content.transcript.filter(\.kept).map(\.index)
        guard kept.count > 12 else { return nil }
        return kept[8]...kept[11]
    }

    @MainActor
    private func stillTime(_ model: ProjectModel, _ time: Double?) -> Double {
        if let time { return min(time, max(0, model.content.duration - 0.001)) }
        guard let c = model.content.captions.first else { return 0 }
        return (c.outputStart + c.outputEnd) / 2
    }

    @MainActor
    private func phoneContent(_ model: ProjectModel, _ mode: PreviewMode,
                              time: Double?) async throws -> PhonePreviewContent {
        let t = stillTime(model, time)
        let image = try await StillFrame.image(model.session, atOutput: t)
        let caption = model.caption(at: t)
        let rect = caption.flatMap { c in model.captionRects.indices.contains(c.id) ? model.captionRects[c.id] : nil }
        return PhonePreviewContent(mode: .constant(mode), safeZones: .constant(mode != .raw), platforms: model.platforms,
                                   video: .still(image), captionRect: rect, title: model.title)
    }

    @MainActor
    private func phone(_ model: ProjectModel, _ mode: PreviewMode, time: Double?) async throws -> AnyView {
        AnyView(try await phoneContent(model, mode, time: time).frame(width: 470, height: 900))
    }

    /// The whole window drawn from `EditorLayout` with still panels (ImageRenderer cannot draw HSplitView or
    /// ScrollView). The same constants size the live window in `ContentView`.
    @MainActor
    private func window(_ model: ProjectModel, paths: EditDayPaths, size: (width: Double, height: Double),
                        libraryOpen: Bool, tall: Bool, time: Double?) async throws -> AnyView {
        let listed = try await Task.detached { try ProjectLibrary.list(paths: paths) }.value
        let phone = try await phoneContent(model, .reels, time: time)
        await LinkedWaveformView.preload(timeline: model.content.timeline, projectDir: model.directory)
        let t = stillTime(model, time)
        let layout = EditorLayout.widths(window: size.width, libraryOpen: libraryOpen)
        let limits = EditorLayout.timelineHeights(window: size.height, audioRows: model.content.inputs.project.audioMix?.tracks.count ?? 0)
        let timelineHeight = tall ? limits.max : limits.ideal
        let top = size.height - EditorLayout.headerHeight - 2 * EditorLayout.dividerWidth - timelineHeight
        model.inspectorTab = .style
        let fixed = EditorLayout.TimelineHeights(min: timelineHeight, ideal: timelineHeight, max: timelineHeight)
        let selected = listed.first { $0.title == model.title }?.path
        return AnyView(
            VStack(spacing: 0) {
                AppHeader(title: model.title, project: model)
                Divider()
                HStack(spacing: 0) {
                    if layout.mode == .column {
                        VStack(spacing: 0) {
                            HStack {
                                ToolbarButton("sidebar.left", help: "Hide library (⌘0)", active: true) {}
                                Spacer()
                            }
                            .padding(.horizontal, 6).padding(.top, 8)
                            SidebarContent(projects: listed, selectedPath: selected, scrollable: false)
                            Spacer(minLength: 0)
                        }
                        .frame(width: layout.rail)
                        .background(Surface.canvas)
                    } else {
                        LibraryRail().frame(width: layout.rail)
                    }
                    Divider()
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            LeftPanelSplit(model: model, scrollable: false)
                            .frame(width: layout.left).clipped().background(Surface.panel)
                            Divider()
                            VStack(spacing: 0) {
                                phone.frame(maxHeight: .infinity)
                                TransportBar(playback: model.playback, still: (t, model.content.duration))
                            }
                            .frame(width: layout.preview).background(Surface.panel)
                            Divider()
                            InspectorView.snapshot(tab: .style) { StyleInspector(model: model, still: true) }
                                .frame(width: layout.inspector).background(Surface.panel)
                        }
                        .frame(height: top)
                        Divider()
                        TimelinePanel(model: model, still: t, heights: fixed)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .background(Surface.canvas).tint(Surface.accent)
            .clipped()
        )
    }

    @MainActor
    private func main(_ model: ProjectModel, paths: EditDayPaths, time: Double?) async throws -> AnyView {
        let listed = try await Task.detached { try ProjectLibrary.list(paths: paths) }.value
        let phone = try await phoneContent(model, .reels, time: time)
        await LinkedWaveformView.preload(timeline: model.content.timeline, projectDir: model.directory)
        let small = self == .mainSmall
        let t = stillTime(model, time)
        return AnyView(
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    SidebarContent(projects: listed, selectedPath: listed.first { $0.title == model.title }?.path,
                                   scrollable: false)
                        .frame(height: small ? 165 : 230)
                    Divider()
                    StatusCenter.snapshot(tab: .activity) {
                        ActivityFeed(entries: model.activity, scrollable: false)
                    }
                }
                .frame(width: small ? 280 : 300)
                Divider()
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: AppHeader.height)
                            Divider()
                            BottomPanel(model: model, scrollable: false)
                        }
                        Divider()
                        VStack(spacing: 0) {
                            phone
                            TransportBar(playback: model.playback, still: (t, model.content.duration))
                        }
                        .frame(width: small ? 300 : 388)
                    }
                    Divider()
                    TimelinePanel(model: model, still: t)
                }
            }
            .frame(width: small ? 1080 : 1402, height: small ? 640 : 920)
        )
    }
}
