import AppKit
import AVFoundation
import EditDayCore
import EditDayPipeline
import SwiftUI

/// "Extract One Sound…": pick one of the sounds found in the clip, or type a range, and put it on its own track.
struct ExtractAudioSheet: View {
    let timeline: TimelineModel
    let request: AudioExtractRequest
    /// Snapshot mode: found sounds, and no AppKit-backed controls.
    var still: [DetectedSound]?
    @Environment(\.dismiss) private var dismiss
    @State private var sounds: [DetectedSound]?
    @State private var problem: String?
    @State private var selected: Double?
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var length: Double?
    @State private var clean = true
    @State private var boost = true
    @State private var player: AVPlayer?

    init(timeline: TimelineModel, request: AudioExtractRequest, still: [DetectedSound]? = nil) {
        self.timeline = timeline; self.request = request; self.still = still
        _start = State(initialValue: still?.first?.start ?? request.part?.lowerBound ?? 0)
        _end = State(initialValue: still?.first?.end ?? request.part?.upperBound ?? 0)
        _sounds = State(initialValue: still)
        _selected = State(initialValue: still?.first?.id)
    }

    /// What can be taken: the clip's part, or the whole file once its length is known.
    private var limits: ClosedRange<Double>? { request.part ?? length.map { 0...$0 } }

    private var range: ClosedRange<Double>? {
        guard let limits, start.isFinite, end.isFinite else { return nil }
        let a = max(limits.lowerBound, start), b = min(limits.upperBound, end)
        return b - a >= 0.01 ? a...b : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Extract One Sound").font(.headline)
                Text(request.title).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            list
            HStack(spacing: 8) {
                field("Start", $start)
                field("End", $end)
                Text("s").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { finishTyping(); play(range) } label: { Label("Listen", systemImage: "play.fill") }
                    .disabled(range == nil).help("Play this part of the original sound")
            }
            VStack(alignment: .leading, spacing: 8) {
                toggle("Clean up noise", $clean)
                toggle("Boost volume", $boost)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Extract", action: extract).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(range == nil || timeline.extractingAudio)
            }
        }
        .padding(16)
        .frame(width: 400)
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    @ViewBuilder private var list: some View {
        let rows = VStack(alignment: .leading, spacing: 4) {
            row(id: nil, title: request.part == nil ? "Whole file" : "Whole clip", detail: "", range: limits)
            ForEach(sounds ?? []) { sound in
                row(id: sound.id, title: TimeLabel.format(sound.start), detail: Self.describe(sound), range: sound.start...max(sound.start, sound.end))
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.secondary).padding(8)
            } else if sounds == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for sounds…").font(.caption).foregroundStyle(.secondary)
                }
                .padding(8)
            } else if sounds?.isEmpty == true {
                Text("No separate sounds found.").font(.caption).foregroundStyle(.secondary).padding(8)
            }
        }
        if still != nil { rows } else { ScrollView { rows }.frame(height: 192) }
    }

    private func row(id: Double?, title: String, detail: String, range: ClosedRange<Double>?) -> some View {
        let isSelected = selected == id
        return HStack(spacing: 8) {
            Button {
                guard let range else { return }
                selected = id
                start = range.lowerBound
                end = range.upperBound
            } label: {
                HStack(spacing: 8) {
                    Text(title).font(.callout.monospacedDigit())
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let range {
                        Text(String(format: "%.2f s", range.upperBound - range.lowerBound))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button { play(range) } label: { Image(systemName: "play.fill").frame(width: 24, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).disabled(range == nil)
                .help("Listen").accessibilityLabel("Listen to \(title)")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(isSelected ? Surface.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private static func describe(_ sound: DetectedSound) -> String {
        guard let hz = sound.toneHz else { return "sound" }
        return hz >= 1000 ? String(format: "tone %.1f kHz", hz / 1000) : String(format: "tone %.0f Hz", hz)
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.callout)
            if still != nil {
                Text(String(format: "%.2f", value.wrappedValue)).font(.callout.monospacedDigit())
            } else {
                TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).frame(width: 64).labelsHidden()
                    .accessibilityLabel("\(title) in seconds of the file")
            }
        }
    }

    @ViewBuilder private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        if still != nil {
            Label(title, systemImage: value.wrappedValue ? "checkmark.square" : "square").font(.callout)
        } else {
            Toggle(title, isOn: value).font(.callout)
        }
    }

    private func load() async {
        guard still == nil, let session = timeline.project?.session else { return }
        if request.part == nil, let seconds = try? await AVURLAsset(url: request.file).load(.duration).seconds, seconds.isFinite {
            length = seconds
            if end == 0 { end = seconds }
        }
        do throws(PipelineError) {
            let found = try await session.findSounds(in: request.source)
            // A sound cut off by the clip's edge is offered as far as the clip goes.
            sounds = found.compactMap { sound in
                guard let limits else { return sound }
                var part = sound
                part.start = max(sound.start, limits.lowerBound)
                part.end = min(sound.end, limits.upperBound)
                return part.end > part.start ? part : nil
            }
        } catch {
            problem = error.message
        }
    }

    private func play(_ range: ClosedRange<Double>?) {
        guard let range else { return }
        timeline.project?.playback.pause()
        player?.pause()
        let item = AVPlayerItem(url: request.file)
        item.forwardPlaybackEndTime = CMTime(seconds: range.upperBound, preferredTimescale: 48_000)
        let next = AVPlayer(playerItem: item)
        player = next
        Task {
            await next.seek(to: CMTime(seconds: range.lowerBound, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
            if player === next { next.play() }
        }
    }

    /// A number being typed only counts once its field gives up the focus, which a button click does not cause.
    private func finishTyping() { NSApp?.keyWindow?.makeFirstResponder(nil) }

    private func extract() {
        finishTyping()
        guard let range else { return }
        timeline.extractAudio(from: request.source, options: AudioExtractionOptions(
            range: range == limits ? nil : range, at: request.at, clean: clean, normalize: boost))
        dismiss()
    }
}
