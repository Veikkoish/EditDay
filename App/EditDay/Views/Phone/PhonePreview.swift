import EditDayCore
import SwiftUI

/// Platform switch + phone + safe-zone toggle. Pure SwiftUI controls so snapshots render them.
struct PhonePreviewContent: View {
    @Binding var mode: PreviewMode
    @Binding var safeZones: Bool
    let platforms: [Platform]
    let video: PhoneVideoSource
    let captionRect: NormalizedRect?
    let title: String
    var note: String?
    var onEditCaption: () -> Void = {}

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                SegmentedBar(options: PreviewMode.allCases, selection: $mode) { $0.label }
                PillToggle(label: "Safe zones", systemImage: "rectangle.dashed", isOn: $safeZones)
                    .opacity(mode == .raw ? 0.35 : 1)
                    .disabled(mode == .raw)
            }
            PhoneFrame(mode: mode, platform: platforms.first { $0.id == mode.platformID }, video: video,
                       showSafeZones: safeZones, captionRect: captionRect, title: title)
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: onEditCaption)
                .help("Double-click to edit the caption on screen")
            if let note {
                Label(note, systemImage: "speaker.wave.1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }
}

/// Live preview bound to a project model.
struct PhonePreview: View {
    @Bindable var model: ProjectModel

    var body: some View {
        PhonePreviewContent(
            mode: $model.previewMode, safeZones: $model.showSafeZones, platforms: model.platforms,
            video: model.playback.hasItem ? .player(model.playback.player) : .empty,
            captionRect: model.currentCaptionRect, title: model.title, note: model.playback.note,
            onEditCaption: { model.editCurrentCaption() })
    }
}
