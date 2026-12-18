import EditDayPipeline
import SwiftUI

/// Transport bar: play/pause, scrubber, time.
struct TransportBar: View {
    let playback: PlaybackController
    /// Fixed (time, duration) to show instead of the player's, for snapshots.
    var still: (time: Double, duration: Double)?

    var body: some View {
        let time = still?.time ?? playback.time
        let duration = still?.duration ?? playback.duration
        return HStack(spacing: 10) {
            Button {
                playback.togglePlay()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 20)
            }
            .buttonStyle(.plain)
            .help("Play/pause (space)")
            GeometryReader { geo in
                let fraction = duration > 0 ? time / duration : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 4)
                    Capsule().fill(Color.accentColor).frame(width: geo.size.width * fraction, height: 4)
                    Circle().fill(Color.accentColor).frame(width: 11, height: 11)
                        .offset(x: (geo.size.width - 11) * fraction)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard geo.size.width > 0 else { return }
                    playback.seek(to: playback.duration * value.location.x / geo.size.width)
                })
            }
            .frame(height: 16)
            Text("\(TimeLabel.format(time)) / \(TimeLabel.format(duration))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// Bottom panel: transcript and caption tabs.
struct BottomPanel: View {
    @Bindable var model: ProjectModel
    var scrollable = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SegmentedBar(options: BottomTab.allCases, selection: $model.bottomTab) { $0.rawValue }
                Spacer()
                if model.bottomTab == .transcript, let range = model.selection {
                    Text("\(range.count)")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Cut") { model.cutSelection() }.help("Cut selected words (⌫)")
                    Button("Restore") { model.restoreSelection() }.help("Restore selected words (⇧⌘R)")
                } else {
                    Text(summary).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            Divider()
            switch model.bottomTab {
            case .transcript: TranscriptView(model: model, scrollable: scrollable)
            case .captions: CaptionListView(model: model, scrollable: scrollable)
            }
            Divider()
            let style = model.content.inputs.style
            HStack {
                Stepper("Size " + style.size.formatted(.percent.precision(.fractionLength(1))),
                        value: Binding(get: { style.size }, set: { model.setCaptionAppearance(size: $0) }),
                        in: 0.02...0.10, step: 0.002)
                Stepper("Height " + style.centerY.formatted(.percent),
                        value: Binding(get: { style.centerY }, set: { model.setCaptionAppearance(centerY: $0) }),
                        in: 0.1...0.9, step: 0.025)
                Picker("Font", selection: Binding(get: { style.font }, set: { model.setCaptionAppearance(font: $0) })) {
                    Text(style.font).tag(style.font)
                }
                if model.pendingWordEdits > 0 { ProgressView().controlSize(.small).accessibilityLabel("Updating captions") }
            }
            .controlSize(.small).padding(6)
        }
    }

    private var summary: String {
        switch model.bottomTab {
        case .transcript:
            let words = model.content.transcript
            return "\(words.filter(\.kept).count) of \(words.count) words kept · v\(model.version)"
        case .captions:
            return "\(model.content.captions.count) captions · double-click to edit"
        }
    }
}

struct EditorView: View {
    let model: ProjectModel

    var body: some View {
        HStack(spacing: 0) {
            ProjectMediaPanel(model: model)
                .frame(minWidth: 105, idealWidth: 155, maxWidth: 185)
            Divider()
            BottomPanel(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct PreviewColumn: View {
    let model: ProjectModel

    var body: some View {
        VStack(spacing: 0) {
            PhonePreview(model: model)
            TransportBar(playback: model.playback)
            if let message = model.playback.error ?? model.reloadError {
                Text(message).font(.caption).foregroundStyle(.red).padding(.bottom, 6)
            }
        }
    }
}
