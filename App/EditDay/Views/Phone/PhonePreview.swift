import EditDayCore
import EditDayPipeline
import SwiftUI

/// Platform switch + phone + safe-zone toggle. Pure SwiftUI controls so snapshots render them.
struct PhonePreviewContent: View {
    @Binding var mode: PreviewMode
    @Binding var safeZones: Bool
    let platforms: [Platform]
    let video: PhoneVideoSource
    let captionRect: NormalizedRect?
    let title: String
    var onEditCaption: () -> Void = {}
    var overlay: ((CGSize) -> AnyView)? = nil

    @ViewBuilder private var controls: some View {
        SegmentedBar(options: PreviewMode.allCases, selection: $mode) { $0.label }
        PillToggle(label: "Safe zones", systemImage: "rectangle.dashed", isOn: $safeZones)
            .opacity(mode == .raw ? 0.35 : 1)
            .disabled(mode == .raw)
    }

    var body: some View {
        VStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { controls }.fixedSize()
                HStack(spacing: 4) {
                    SegmentedBar(options: PreviewMode.allCases, selection: $mode) { $0.label }
                    Button {
                        safeZones.toggle()
                    } label: {
                        Image(systemName: "rectangle.dashed")
                            .foregroundStyle(safeZones ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(mode == .raw)
                    .accessibilityLabel("Safe zones")
                    .accessibilityValue(safeZones ? "On" : "Off")
                    .help("Toggle safe zones")
                }
            }
            PhoneFrame(mode: mode, platform: platforms.first { $0.id == mode.platformID }, video: video,
                       showSafeZones: safeZones, captionRect: captionRect, title: title, overlay: overlay)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: onEditCaption)
                .help("Double-click to edit the text card or caption on screen")
        }
        .padding(6)
    }
}

/// Live preview bound to a project model.
struct PhonePreview: View {
    @Bindable var model: ProjectModel
    @State private var editingText: TextCardEdit?

    var body: some View {
        PhonePreviewContent(
            mode: $model.previewMode, safeZones: $model.showSafeZones, platforms: model.platforms,
            video: model.playback.hasItem ? .player(model.playback.player) : .empty,
            captionRect: model.currentCaptionRect, title: model.title,
            onEditCaption: { editOnScreen() }, overlay: overlayHandles)
        .popover(item: $editingText) { edit in TextCardEditor(model: model, edit: edit) }
    }
    private var overlayHandles: ((CGSize) -> AnyView)? {
        guard model.inspectorTab == .selection, case .graphic(let id) = model.timeline.selected,
              let layer = model.content.timeline.cutaways.first(where: { $0.id == id && $0.outputStart <= model.playback.time && model.playback.time < $0.outputEnd }),
              let clip = model.content.inputs.project.cutaways.first(where: { $0.id == id }) else { return nil }
        return { _ in AnyView(OverlayTransformHandles(model: model, cutaway: clip, box: layer.placement.box).id(id)) }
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
            model.inspectorTab = .selection
            editingText = TextCardEdit(cutaway: card, base: model.base)
        } else { model.editCurrentCaption() }
    }

}
