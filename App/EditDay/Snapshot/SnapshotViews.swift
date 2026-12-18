import EditDayCore
import EditDayPipeline
import SwiftUI

/// Fixed-size, non-scrolling compositions of the app's views for `--snapshot`.
enum SnapshotKind: String, CaseIterable {
    case timelineZoom = "timeline-zoom"
    case mainSmall = "main-small"
    case main, transcript, activity, usage, timeline
    case phoneTikTok = "phone-tiktok"
    case phoneReels = "phone-reels"
    case phoneShorts = "phone-shorts"
    case phoneRaw = "phone-raw"
    case publish
    case shortcuts
    case publishInstagram = "publish-instagram"
    case publishTikTok = "publish-tiktok"
    case windowMin = "window-min"
    case windowFull = "window-full"
    case timelineTall = "timeline-tall"

    @MainActor
    func makeView(projectDir: URL, time: Double? = nil, select: String? = nil) async throws -> AnyView {
        let paths = EditDayPaths()
        let model = try await ProjectModel.open(projectDir, paths: paths, live: false)
        switch self {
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
            return AnyView(InspectorView.snapshot(tab: .activity) {
                ActivityFeed(entries: model.activity, scrollable: false)
            }.frame(width: 340, height: 900))
        case .usage:
            let report = try await usage(paths)
            return AnyView(InspectorView.snapshot(tab: .usage) {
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
                        .background(Color(white: 0.10))
                    } else {
                        LibraryRail().frame(width: layout.rail)
                    }
                    Divider()
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            BottomPanel(model: model, scrollable: false).frame(width: layout.left)
                            Divider()
                            VStack(spacing: 0) {
                                phone.frame(maxHeight: .infinity)
                                TransportBar(playback: model.playback, still: (t, model.content.duration))
                            }
                            .frame(width: layout.preview)
                            Divider()
                            InspectorView.snapshot(tab: .style) { StyleInspector(model: model, still: true) }
                                .frame(width: layout.inspector)
                        }
                        .frame(height: top)
                        Divider()
                        TimelinePanel(model: model, still: t, heights: fixed)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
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
                    InspectorView.snapshot(tab: .activity) {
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

extension InspectorView {
    /// Inspector chrome around a non-scrolling body, for snapshots.
    static func snapshot<Body: View>(tab: InspectorTab, @ViewBuilder body: () -> Body) -> some View {
        VStack(spacing: 0) {
            SegmentedBar(options: InspectorTab.allCases, selection: .constant(tab), label: { $0.rawValue }, horizontalPadding: 8)
                .padding(.vertical, 8)
            Divider()
            body()
        }
    }
}
