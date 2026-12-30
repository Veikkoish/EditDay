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
    case exportChecks = "export-checks"
    /// The whole export sheet; draw it with `--native` (`--select 4k`).
    case exportSheet = "export"
    case shortcuts
    /// Asking for the name and shape of a project (`--native`), and changing the shape (`--select 1:1` or `60`).
    case newProject = "new-project", format
    /// Editing in a creator style (`--native`, `--select save`, `report` or `empty`).
    case creatorStyle = "creator-style"
    case style
    case publishInstagram = "publish-instagram"
    case publishTikTok = "publish-tiktok"
    case windowMin = "window-min"
    case windowFull = "window-full"
    case timelineTall = "timeline-tall"
    /// The Colors panel alone (`--select <width>`, with `video`, `footage` or `ungraded` after a comma), and the window with it open.
    case colors, windowColors = "window-colors"
    /// The chat with a sample conversation (`--select empty` or `working`, or a width), and the window with it open.
    case agent, windowAgent = "window-agent"
    /// Media from the phone (`--select connect`, `empty` or `fetching`).
    case inbox
    case audio
    case soundEffects = "sound-effects"
    /// The Review tab at its narrowest (`--select <width>` for another), and what it says when there is nothing left.
    case review, reviewEmpty = "review-empty"
    /// The list of captions, hidden ones too.
    case captions
    /// The Images tab with results, one of them chosen, and offline.
    case images, imagesOffline = "images-offline"
    case timelineAudio = "timeline-audio"
    /// The top bar while busy: counting, several at once, not countable, and narrow.
    case headerWork = "header-work"
    /// A photo or video overlay (`--select <id>`) with a camera move and highlights, and the Extract Audio sheet.
    case pictureEditor = "picture-editor"
    /// The settings of a motion graphic (`--select <id>`).
    case graphic
    /// The Blender panel (`--select <source>`), with a frame made earlier if there is one.
    case blender
    /// The right edge alone (`--select` as for `timeline`; nothing = the whole video). `--native` draws the real controls with every group open.
    case inspector
    case mixer
    case text
    case textEdit = "text-edit"
    /// A Lower third text card added at `--time` on a scratch copy and rendered, shown on the phone preview.
    case phoneText = "phone-text"

    @MainActor
    func makeView(projectDir: URL, time: Double? = nil, select: String? = nil,
                  preset: String? = nil) async throws -> AnyView {
        let paths = EditDayPaths()
        let sampleAudio = self == .audio || self == .timelineAudio || self == .mixer
        let dir = preset == nil && !sampleAudio && self != .phoneText && self != .pictureEditor && self != .reviewEmpty ? projectDir : try Self.scratchCopy(of: projectDir)
        if sampleAudio { try Self.addSampleAudio(to: dir) }
        let model = try await ProjectModel.open(dir, paths: paths, live: false)
        if sampleAudio { try await Self.commitSampleMix(model); await ImportedAudioLane.preload(model: model) }
        model.panels = PanelsModel(key: nil)
        if let preset {
            let base = model.base
            guard await model.commit({ s throws(PipelineError) in
                try await s.setCaptionStyle(CaptionStyleEdit(preset: preset), base: base)
            }) else { throw PipelineError.user(model.errorMessage ?? "--preset \(preset) failed") }
        }
        switch self {
        case .mixer:
            await MixerMeter.preload(model)
            // `--select voice` shows the voice being enhanced.
            if select == "voice" {
                var mix = model.content.inputs.project.audioMix ?? ProjectAudio()
                mix.voiceEnhance = VoiceEnhance.standard
                let changed = mix, base = model.base
                _ = await model.commit { s throws(PipelineError) in try await s.setAudioMix(changed, expected: base) }
                model.voiceEnhancer.showStill(.making(0.42))
            }
            return AnyView(Mixer(model: model, still: true, now: time ?? 2).frame(width: select.flatMap(Double.init) ?? 300).background(Surface.panel))
        case .graphic:
            guard let cutaway = model.content.inputs.project.cutaways.first(where: { $0.kind == .motion && (select == nil || $0.id == select) }) else {
                throw PipelineError.user("--select: no motion graphic")
            }
            model.timeline.selected = .graphic(cutaway.id)
            await model.timeline.loadMotionStatus()
            await ClipThumbnail.preload(model)
            return AnyView(GraphicsPanel(model: model, still: true).frame(width: 340).background(Surface.panel)
                .environment(\.snapshotTemplates, MotionPipeline().templates()))
        case .inspector:
            try await selectStill(model, select)
            let templates = MotionPipeline().templates()
            let native = CommandLine.arguments.contains("--native")
            return AnyView(InspectorView(model: model, still: !native, now: stillTime(model, time))
                .environment(\.snapshotTemplates, templates).environment(\.snapshotFoldsOpen, native).frame(width: 300, height: native ? 1500 : 900).background(Surface.panel))
        case .blender:
            await ClipThumbnail.preload(model)
            model.blender.showStill(model, source: select)
            return AnyView(BlenderPanel(model: model, shots: model.blender, still: true).frame(width: 340).background(Surface.panel))
        case .textEdit:
            guard let preset = TextCardPreset.all.first(where: { $0.name == "Quote" }) else { throw PipelineError.user("Missing text preset") }
            var card = Cutaway(id: "draft", start: .t(0), end: .t(3), kind: .motion,
                               params: preset.params(text: "One clear idea at a time."))
            card.manualRange = 0...min(3, model.content.duration)
            let image = try await TextCardPreview.image(cutaway: card, params: preset.params(text: "One clear idea at a time."),
                                                       inputs: model.content.inputs, projectDir: dir, with: model.textCards.still)
            return AnyView(TextCardEditor(model: model, edit: TextCardEdit(cutaway: card, base: model.base),
                                          still: true, initialPreview: image))
        case .quickStart:
            return AnyView(QuickStartGuide(dismiss: {}).padding(24).frame(width: 440, height: 320))
        case .setup:
            return AnyView(SetupDefaultsView())
        case .settings:
            return AnyView(SettingsView(paths: paths, snapshot: true, speech: await SpeechLanguages.report(paths: paths)))
        case .errorToast:
            return AnyView(ErrorToast(message: "Could not save your edit. The project is busy; try again.", dismiss: {})
                .padding(24).frame(width: 430, height: 240))
        case .headerWork:
            let reverse = WorkItem(id: "a", title: "Reversing clip", fraction: 0.42)
            let cut = WorkItem(id: "b", title: "Cutting out person", fraction: 0.07)
            let captions = WorkItem(id: "c", title: "Generating captions", fraction: nil)
            let job = BlenderJob(id: "d", pid: 0, project: projectDir.path, title: "Blender final run", step: "Palm rest coils (2 of 5)",
                                 fraction: 0.31, secondsLeft: 540, started: Date())
            var queued = job
            (queued.id, queued.fraction, queued.title, queued.step) = ("e", 0, "Rendering a shot with a rather long name", "Preparing the model")
            let blender = BlenderJobsModel.item(job), starting = BlenderJobsModel.item(queued)
            (queued.id, queued.step) = ("f", BlenderStep.waiting.title)
            let waiting = BlenderJobsModel.item(queued), cancelling = BlenderJobsModel.item(job, cancelling: true)
            return AnyView(VStack(spacing: 0) {
                ForEach([[reverse], [cut, reverse], [captions], [blender], [starting], [waiting], [cancelling], [reverse, blender], [blender, waiting]], id: \.self) { AppHeader(title: model.title, project: model, work: $0) }
                AppHeader(title: model.title, project: model, work: [reverse, cut]).frame(width: 560)
                AppHeader(title: model.title, project: model, work: [blender]).frame(width: 560)
                AppHeader(title: model.title, project: model, work: [waiting, reverse]).frame(width: 560)
            }.frame(width: 1100))
        case .audio:
            model.bottomTab = .audio
            return AnyView(AudioSnapshot(model: model).frame(width: 420, height: 560))
        case .soundEffects:
            model.bottomTab = .audio
            return AnyView(SoundEffectsSnapshot(model: model).frame(width: 420, height: 480))
        case .text:
            model.bottomTab = .text
            return AnyView(VStack(spacing: 0) {
                HStack { SegmentedBar(options: BottomTab.allCases, selection: .constant(BottomTab.text)) { $0.rawValue }; Spacer() }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                Divider()
                TextPanel(model: model, still: true)
            }.frame(width: 420, height: 360))
        case .review, .reviewEmpty:
            model.bottomTab = .review
            while self == .reviewEmpty, let next = model.suggestions.first, let digest = model.content.wordsDigest {
                let base = model.base
                guard await model.commit({ s throws(PipelineError) in
                    try await s.dismissSuggestion(id: next.id, expected: base, wordsDigest: digest)
                }) else { throw PipelineError.user(model.errorMessage ?? "review-empty: could not dismiss") }
            }
            return AnyView(WorkPanel(panel: .text, model: model, scrollable: false)
                .frame(width: select.flatMap(Double.init) ?? 280, height: 480).background(Surface.panel))
        case .captions:
            return AnyView(CaptionsTab(model: model, scrollable: false).frame(width: select.flatMap(Double.init) ?? 280, height: 360).background(Surface.panel))
        case .images, .imagesOffline:
            return AnyView(Self.imagePanel(model, offline: self == .imagesOffline, width: select.flatMap(Double.init) ?? 280))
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
        case .pictureEditor:
            return try await Self.pictureEditor(model, select: select)
        case .timelineAudio:
            return try await timeline(model, time: time, select: select)
        case .style:
            model.captionStyleOpen = true
            return AnyView(CaptionsTab(model: model, scrollable: false).frame(width: 340, height: 1010))
        case .newProject:
            return AnyView(NewProjectSheet(create: { _, _, _ in }, paths: paths))
        case .format:
            return AnyView(FormatPopover(model: model, picked: select.flatMap(CanvasShape.init(text:)), pickedRate: select.flatMap(FrameRate.init(text:))))
        case .shortcuts:
            return AnyView(ShortcutSheet().frame(width: 640))
        case .publish:
            let publish = PublishModel(directory: projectDir, paths: paths, frozen: .disconnected)
            return AnyView(PublishYouTubeView(model: publish, still: true).padding(20).frame(width: 460, height: 420))
        case .exportChecks:
            let found = ExportChecks.run(model.content, projectDir: dir).issues
            let samples = [ExportIssue(kind: .fastCaption, message: "“electromagnetic induction” shows for only 0.31 s.", time: 2.4),
                           ExportIssue(kind: .license, message: "A photo with quite a long file name.jpg: CC BY-SA 4.0 needs a credit to The Photographer.", time: 3)]
            return AnyView(ExportCheckList(issues: found + samples, show: { _ in }).padding(20).frame(width: 540))
        case .exportSheet:
            let cover = try await CoverPicture.image(content: model.content)
            return AnyView(ExportSheet(model: model, size: select.flatMap(ExportSize.init(rawValue:)) ?? .standard, cover: cover))
        case .publishInstagram:
            let publish = InstagramPublishModel(directory: projectDir, paths: paths, frozen: .disconnected)
            return AnyView(PublishInstagramView(model: publish, still: true).padding(20).frame(width: 460, height: 420))
        case .publishTikTok:
            let publish = TikTokPublishModel(directory: projectDir, paths: paths, frozen: .disconnected)
            return AnyView(PublishTikTokView(model: publish, still: true).padding(20).frame(width: 460, height: 420))
        case .phoneRaw where select != nil:  // `--select c3` shows the handles of a text card
            try await selectStill(model, select)
            return try await phone(model, .raw, time: time)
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
        case .colors, .windowColors:
            model.panels.show(.colors)
            // For example `--select 320,video`.
            let options = select?.split(separator: ",").map(String.init) ?? []
            model.color.scope = options.contains("video") ? .video : options.contains("footage") ? .footage : .clip
            model.color.bypass = options.contains("ungraded")
            let at = time ?? 1
            model.timeline.selected = model.content.gradeClip(at: at).flatMap { clip in
                switch clip.target { case .cut(let id): .picture(id); case .overlay(let id): .graphic(id); case .video: nil }
            }
            model.color.retarget()
            await model.color.prepareStill(try? await StillFrame.image(model.session, atOutput: at))
            if self == .colors {
                return AnyView(ColorPanel(project: model, color: model.color, scrollable: false)
                    .frame(width: options.lazy.compactMap(Double.init).first ?? 320, height: 1440).background(Surface.panel))
            }
            return try await window(model, paths: paths, size: (1512, 945), libraryOpen: false, tall: false, time: at)
        case .agent, .windowAgent:
            return try await agent(model, paths: paths, time: time, select: select)
        case .inbox: return Self.inbox(select)
        case .creatorStyle: return Self.styles(model, select)
        case .windowFull:
            return try await window(model, paths: paths, size: (1512, 945), libraryOpen: true, tall: false, time: time)
        case .timelineTall:
            return try await window(model, paths: paths, size: (1280, 800), libraryOpen: false, tall: true, time: time)
        }
    }

    @MainActor
    private func selectStill(_ model: ProjectModel, _ select: String?) async throws {
        // `--select a,b,c`: the first plain, the rest ⌘-toggled into a multi-selection.
        for (n, item) in (select?.split(separator: ",").map(String.init) ?? []).enumerated() {
            let target: PrecisionTarget
            if item.hasPrefix("card:"), let c = Int(item.dropFirst(5)),
               let found = model.content.captions.first(where: { $0.card == c }) {
                target = .caption(model.content.timeline.captions[found.id].id)
            } else if item.hasPrefix("picture:"), let i = Int(item.dropFirst(8)), model.content.map.entries.indices.contains(i) {
                target = .picture(model.content.map.entries[i].cutID)
            } else if item.hasPrefix("audio:"), let i = Int(item.dropFirst(6)),
                      let tracks = model.content.inputs.project.audioMix?.tracks, tracks.indices.contains(i) {
                target = .audio(tracks[i].id)
            } else if model.timeline.blocks.contains(where: { $0.id == item }) {
                target = .graphic(item)
            } else {
                throw PipelineError.user("--select: no cutaway, picture:N, audio:N or caption card '\(item)'")
            }
            if n == 0 { model.timeline.selected = target } else { model.timeline.selection.toggle(target) }
        }
        switch model.timeline.selected {
        case .picture(let id):
            model.stabilizer.showStill(StabilizationInfo.of("V1:" + id, in: model.content), for: "V1:" + id)
            model.framing.showStill(FaceFraming.of(id, in: model.content), for: id)
        case .graphic(let id): model.stabilizer.showStill(StabilizationInfo.of(id, in: model.content), for: id)
        default: break
        }
        await model.timeline.loadMotionStatus()
    }

    @MainActor
    private func timeline(_ model: ProjectModel, time: Double?, select: String?) async throws -> AnyView {
        try await selectStill(model, select)
        let t = stillTime(model, time)
        await LinkedWaveformView.preload(timeline: model.content.timeline, projectDir: model.directory)
        await ImportedAudioLane.preload(model: model)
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
                InspectorView(model: model, still: true, now: t).frame(width: 320)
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
        var overlay: ((CGSize) -> AnyView)?
        if case .graphic(let id) = model.timeline.selected, let layer = model.content.timeline.cutaways.first(where: { $0.id == id }),
           let card = model.content.inputs.project.cutaways.first(where: { $0.id == id }), TextCard.isCard(card) {
            await model.textCards.measure(id)
            overlay = { _ in AnyView(TextBoxHandles(model: model, cutaway: card, page: layer.placement.box, pivot: layer.pivot ?? OverlayPivot())) }
        }
        return PhonePreviewContent(mode: .constant(mode), safeZones: .constant(mode != .raw), platforms: model.platforms, format: model.content.inputs.project.format,
                                   video: .still(image), captionRect: rect,
                                   graphicRects: model.content.timeline.cutaways.compactMap { $0.visibleFootprint(atOutput: t) },
                                   title: model.title, overlay: overlay)
    }

    @MainActor
    private func phone(_ model: ProjectModel, _ mode: PreviewMode, time: Double?) async throws -> AnyView {
        AnyView(try await phoneContent(model, mode, time: time).frame(width: 470, height: 900))
    }

    /// The whole window drawn from `EditorLayout` with still panels (ImageRenderer cannot draw HSplitView or
    /// ScrollView). The same constants size the live window in `ContentView`.
    @MainActor
    func window(_ model: ProjectModel, paths: EditDayPaths, size: (width: Double, height: Double),
                        libraryOpen: Bool, tall: Bool, time: Double?) async throws -> AnyView {
        let listed = try await Task.detached { try ProjectLibrary.list(paths: paths) }.value
        let phone = try await phoneContent(model, .reels, time: time)
        await LinkedWaveformView.preload(timeline: model.content.timeline, projectDir: model.directory)
        await ImportedAudioLane.preload(model: model)
        let t = stillTime(model, time)
        let layout = EditorLayout.widths(window: size.width, libraryOpen: libraryOpen, format: model.content.inputs.project.format)
        let limits = EditorLayout.timelineHeights(window: size.height, audioRows: model.timeline.audioRows.count)
        let timelineHeight = tall ? limits.max : limits.ideal
        let top = size.height - EditorLayout.headerHeight - 2 * EditorLayout.dividerWidth - timelineHeight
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
                            SidebarContent(projects: listed, archives: (try? ProjectArchives.list(paths: paths)) ?? [], selectedPath: selected, scrollable: false)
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
                                    .overlay(alignment: .bottomLeading) { FormatButton(format: model.content.inputs.project.format).padding(8) }
                                TransportBar(playback: model.playback, still: (t, model.content.duration))
                            }
                            .frame(width: layout.preview).background(Surface.panel)
                            Divider()
                            InspectorView(model: model, still: true, now: t)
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
        await ImportedAudioLane.preload(model: model)
        let small = self == .mainSmall
        let t = stillTime(model, time)
        return AnyView(
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    SidebarContent(projects: listed, archives: (try? ProjectArchives.list(paths: paths)) ?? [], selectedPath: listed.first { $0.title == model.title }?.path,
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
