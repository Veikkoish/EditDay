import EditDayCore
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
                Image(systemName: playback.isAtEnd ? "arrow.counterclockwise" : playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isAtEnd ? "Replay" : playback.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("play-pause")
            .help(playback.isAtEnd ? "Replay from start (space)" : "Play/pause (space)")
            GeometryReader { geo in
                let fraction = duration > 0 ? min(max(time / duration, 0), 1) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 4)
                    Capsule().fill(Surface.accent).frame(width: geo.size.width * fraction, height: 4)
                    Circle().fill(Surface.accent).frame(width: 11, height: 11)
                        .offset(x: (geo.size.width - 11) * fraction)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard geo.size.width > 0 else { return }
                    playback.seek(to: playback.duration * value.location.x / geo.size.width, precise: false)
                }.onEnded { value in
                    guard geo.size.width > 0 else { return }
                    playback.seek(to: playback.duration * value.location.x / geo.size.width)
                })
            }
            .frame(height: 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playhead")
            .accessibilityValue(TimeLabel.format(time))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.seek(to: time + 1)
                case .decrement: playback.seek(to: time - 1)
                @unknown default: break
                }
            }
            Text("\(TimeLabel.format(time)) / \(TimeLabel.format(duration))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// Left work panel: Transcript, Captions, Text, Review, Media, Audio and Images tabs.
struct BottomPanel: View {
    @Bindable var model: ProjectModel
    var scrollable = true
    /// The tabs this panel offers. The editor shows two panels: text work (Transcript, Captions, Text, Review) and
    /// media work (Media, Audio, Images).
    var tabs: [BottomTab] = BottomTab.allCases
    var usesMediaTab = false

    private var tab: Binding<BottomTab> { usesMediaTab ? $model.mediaTab : $model.bottomTab }
    private var current: BottomTab { usesMediaTab ? model.mediaTab : model.bottomTab }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    SegmentedBar(options: tabs, selection: tab) { $0.rawValue }
                    Spacer(minLength: 0)
                    Text(summary).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 0) { SegmentedBar(options: tabs, selection: tab) { $0.rawValue }; Spacer(minLength: 0) }
                HStack(spacing: 0) { SegmentedBar(options: tabs, selection: tab, label: { $0.rawValue }, horizontalPadding: 8); Spacer(minLength: 0) }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .layoutPriority(1)
            if current == .transcript, let range = model.selection {
                HStack(spacing: 8) {
                    Text("\(range.count) selected").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Cut") { model.cutSelection() }.help("Cut selected words (⌫)")
                    Button("Restore") { model.restoreSelection() }.help("Restore selected words (⇧⌘R)")
                }
                .padding(.horizontal, 12).padding(.bottom, 7)
            }
            Divider()
            Group {
                switch current {
                case .transcript: TranscriptView(model: model, scrollable: scrollable)
                case .captions: CaptionListView(model: model, scrollable: scrollable)
                case .media: ProjectMediaPanel(model: model)
                case .audio: AudioPanel(model: model)
                case .text: TextPanel(model: model, still: !scrollable)
                case .images: ImagePanel(model: model, still: !scrollable)
                case .review: SuggestionPanel(model: model, scrollable: scrollable)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
    }

    private var summary: String {
        switch current {
        case .transcript:
            let words = model.content.transcript
            return "\(words.filter(\.kept).count) of \(words.count) words kept · v\(model.version)"
        case .captions:
            return "\(counted(model.content.captions.count, "caption")) · double-click to edit"
        case .media:
            return "Footage and stills"
        case .audio:
            let count = model.content.inputs.project.audioMix?.tracks.count ?? 0
            return count == 0 ? "Music and voice-over" : "\(count) audio track\(count == 1 ? "" : "s")"
        case .text:
            return "Titles and captions-style text cards"
        case .images:
            return "Pictures from the web"
        case .review:
            return counted(model.suggestions.count, "suggestion")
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
