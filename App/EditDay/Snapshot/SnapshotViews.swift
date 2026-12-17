import EditDayCore
import EditDayPipeline
import SwiftUI

/// Fixed-size, non-scrolling compositions of the app's views for `--snapshot`.
enum SnapshotKind: String, CaseIterable {
    case main, transcript, activity, usage, timeline
    case phoneTikTok = "phone-tiktok"
    case phoneReels = "phone-reels"
    case phoneShorts = "phone-shorts"
    case phoneRaw = "phone-raw"

    @MainActor
    func makeView(projectDir: URL, time: Double? = nil, select: String? = nil) async throws -> AnyView {
        let paths = EditDayPaths()
        let model = try await ProjectModel.open(projectDir, paths: paths, live: false)
        switch self {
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
        case .timeline:
            return try await timeline(model, time: time, select: select)
        case .main:
            return try await main(model, paths: paths, time: time)
        }
    }

    @MainActor
    private func timeline(_ model: ProjectModel, time: Double?, select: String?) async throws -> AnyView {
        if let select {
            if select.hasPrefix("card:"), let n = Int(select.dropFirst(5)),
               model.content.inputs.detailed.cards.indices.contains(n) {
                model.timeline.selected = .card(n)
            } else if model.timeline.blocks.contains(where: { $0.id == select }) {
                model.timeline.selected = .cutaway(select)
            } else {
                throw PipelineError.user("--select: no cutaway or caption card '\(select)'")
            }
        }
        model.inspectorTab = .selection
        await model.timeline.loadMotionStatus()
        let t = stillTime(model, time)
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

    @MainActor
    private func main(_ model: ProjectModel, paths: EditDayPaths, time: Double?) async throws -> AnyView {
        let listed = try await Task.detached { try ProjectLibrary.list(paths: paths) }.value
        let phone = try await phoneContent(model, .tiktok, time: time)
        return AnyView(
            HStack(spacing: 0) {
                SidebarContent(projects: listed, selectedPath: listed.first { $0.title == model.title }?.path,
                               scrollable: false)
                    .frame(width: 220)
                Divider()
                VStack(spacing: 0) {
                    phone.frame(height: 610)
                    TransportBar(playback: model.playback, still: (stillTime(model, time), model.content.duration))
                    Divider()
                    BottomPanel(model: model, scrollable: false)
                }
                .frame(width: 880)
                Divider()
                InspectorView.snapshot(tab: .activity) {
                    ActivityFeed(entries: model.activity, scrollable: false)
                }
                .frame(width: 300)
            }
            .frame(width: 1402, height: 920)
        )
    }
}

extension InspectorView {
    /// Inspector chrome around a non-scrolling body, for snapshots.
    static func snapshot<Body: View>(tab: InspectorTab, @ViewBuilder body: () -> Body) -> some View {
        VStack(spacing: 0) {
            SegmentedBar(options: InspectorTab.allCases, selection: .constant(tab)) { $0.rawValue }
                .padding(.vertical, 8)
            Divider()
            body()
        }
    }
}
