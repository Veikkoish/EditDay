import EditDayCore
import EditDayPipeline
import SwiftUI

/// Platform switch + phone + safe-zone toggle. Pure SwiftUI controls so snapshots render them.
struct PhonePreviewContent: View {
    @Binding var mode: PreviewMode
    @Binding var safeZones: Bool
    /// None for a video no phone app shows full screen: it is drawn plain, without the choice of an app.
    let platforms: [Platform]
    var format: EditDayCore.Format = .vertical1080
    let video: PhoneVideoSource
    let captionRect: NormalizedRect?
    var graphicRects: [NormalizedRect] = []
    let title: String
    var onEditCaption: () -> Void = {}
    var overlay: ((CGSize) -> AnyView)? = nil
    var navigation: CaptionZoneControls? = nil

    @ViewBuilder private var controls: some View {
        SegmentedBar(options: PreviewMode.allCases, selection: $mode) { $0.label }
        PillToggle(label: "Safe zones", systemImage: "rectangle.dashed", isOn: $safeZones)
            .opacity(mode == .raw ? 0.35 : 1)
            .disabled(mode == .raw)
    }

    var body: some View {
        VStack(spacing: 10) {
            if !platforms.isEmpty { switcher }
            Group {
                if platforms.isEmpty {
                    PlainFrame(aspect: format.aspect, video: video, overlay: overlay)
                } else {
                    PhoneFrame(mode: mode, platform: platforms.first { $0.id == mode.platformID }, video: video,
                               showSafeZones: safeZones, captionRect: captionRect, graphicRects: graphicRects, title: title, overlay: overlay)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onEditCaption)
            .help("Double-click to edit the text card or caption on screen")
            if safeZones, mode != .raw, !platforms.isEmpty, let navigation {
                navigation
            }
        }
        .padding(6)
    }

    private var switcher: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { controls }.fixedSize()
            HStack(spacing: 4) {
                SegmentedBar(options: PreviewMode.allCases, selection: $mode) { $0.label }
                Button {
                    safeZones.toggle()
                } label: {
                    Image(systemName: "rectangle.dashed")
                        .foregroundStyle(safeZones ? Surface.accent : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(mode == .raw)
                .accessibilityLabel("Safe zones")
                .accessibilityValue(safeZones ? "On" : "Off")
                .help("Toggle safe zones")
            }
        }
    }
}

/// Live preview bound to a project model.
struct PhonePreview: View {
    @Bindable var model: ProjectModel
    @State private var editingText: TextCardEdit?
    @State private var enlarged = false

    var body: some View {
        PhonePreviewContent(
            mode: $model.previewMode, safeZones: $model.showSafeZones, platforms: model.platforms, format: model.content.inputs.project.format,
            video: model.playback.hasItem ? .player(model.playback.player) : .empty,
            captionRect: model.currentCaptionRect, graphicRects: model.currentGraphicRects, title: model.title,
            onEditCaption: { editOnScreen() }, overlay: overlayHandles, navigation: zoneControls)
        .popover(item: $editingText) { edit in TextCardEditor(model: model, edit: edit) }
        .overlay(alignment: .bottomLeading) { FormatButton(format: model.content.inputs.project.format, model: model).padding(8) }
        .overlay(alignment: .bottomTrailing) {
            Button { enlarged = true } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(6)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .padding(10)
            .help("Open a bigger preview")
            .accessibilityLabel("Enlarge preview")
        }
        .sheet(isPresented: $enlarged) { EnlargedPreview(model: model) }
    }
    private var zoneControls: CaptionZoneControls? { CaptionZoneControls(model: model) }
    /// Drag handles for the selected graphic, or else for the text card showing at the playhead, so text can be
    /// moved straight on the preview without selecting it first (a drag selects it).
    private var overlayHandles: ((CGSize) -> AnyView)? {
        let time = model.playback.time
        let visible = model.content.timeline.cutaways.filter { $0.outputStart <= time && time < $0.outputEnd }
        let clips = model.content.inputs.project.cutaways
        let selectedID: String? = {
            guard case .graphic(let id) = model.timeline.selected else { return nil }
            return id
        }()
        let layer = visible.first { $0.id == selectedID } ?? visible.last { layer in
            clips.first { $0.id == layer.id }?.params?["template"]?.stringValue == "text-card"
        }
        if layer == nil, let cut = placedClip(at: time) { return { _ in AnyView(ClipTransformHandles(model: model, cut: cut).id("V1:" + cut.id)) } }
        guard let layer, let clip = clips.first(where: { $0.id == layer.id }) else { return nil }
        if TextCard.isCard(clip) { return { _ in AnyView(TextBoxHandles(model: model, cutaway: clip, page: layer.placement.box, pivot: layer.pivot ?? OverlayPivot()).id(clip.id)) } }
        return { _ in AnyView(OverlayTransformHandles(model: model, cutaway: clip, box: layer.placement.box, pivot: layer.pivot ?? OverlayPivot()).id(clip.id)) }
    }

    /// The selected V1 clip, when it was given a place. One that fills the canvas gets no handles: a careless drag would move it. In a
    /// layout the picture is in the layout's frame, so its numbers are not the canvas's.
    private func placedClip(at time: Double) -> Cut? {
        guard case .picture(let id) = model.timeline.selected, model.content.timeline.compositionSection(atMs: Int((time * 1000).rounded())) == nil,
              let entry = model.content.map.entries.first(where: { $0.cutID == id }), entry.outputStart <= time, time < entry.outputEnd else { return nil }
        return TimelineBuilder.effectiveCuts(model.content.inputs.project).first { $0.id == id && $0.transform?.moves == true && $0.hidden != true }
    }

    private func editOnScreen() {
        let time = model.playback.time
        let textIDs = Set(model.content.inputs.project.cutaways.filter { $0.params?["template"]?.stringValue == "text-card" }.map(\.id))
        let visible = model.content.timeline.cutaways.last {
            $0.outputStart <= time && time < $0.outputEnd && textIDs.contains($0.id)
        }
        if let visible, let card = model.content.inputs.project.cutaways.first(where: { $0.id == visible.id }),
           card.params?["template"]?.stringValue == "text-card" {
            guard !model.timeline.isLocked(.graphic(card.id)) else {
                model.statusLine = "Unlock the track before editing its text."
                return
            }
            model.playback.pause()
            model.timeline.selected = .graphic(card.id)
            editingText = TextCardEdit(cutaway: card, base: model.base)
        } else { model.editCurrentCaption() }
    }

}

/// A larger copy of the preview in a resizable sheet. It shares the project's player, so playback stays in sync.
struct EnlargedPreview: View {
    @Bindable var model: ProjectModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            PhonePreviewContent(
                mode: $model.previewMode, safeZones: $model.showSafeZones, platforms: model.platforms, format: model.content.inputs.project.format,
                video: model.playback.hasItem ? .player(model.playback.player) : .empty,
                captionRect: model.currentCaptionRect, graphicRects: model.currentGraphicRects, title: model.title, navigation: CaptionZoneControls(model: model))
            TransportBar(playback: model.playback)
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .frame(minWidth: 560, idealWidth: 760, minHeight: 640, idealHeight: 920)
        .background(Surface.canvas)
    }
}
