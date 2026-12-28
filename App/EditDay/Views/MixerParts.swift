import EditDayCore
import EditDayPipeline
import SwiftUI

/// How loud a row is at the playhead. The only part of the Mixer that is drawn again while the video plays.
struct MixerMeter: View {
    let model: ProjectModel
    /// Index of the audio row; nil = the camera.
    let row: Int?
    /// Fixed time, for snapshots.
    var now: Double?
    @State private var peaks: [String: [UInt8]] = [:]
    /// Loaded up front for snapshots (ImageRenderer does not run `.task`). Keyed by file.
    static var preloaded: [String: [UInt8]] = [:]

    var body: some View {
        let reading = SoundMeter.reading(sounds, at: now ?? model.playback.time)
        GeometryReader { box in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) { Capsule().fill(Lane.audio).frame(width: box.size.width * reading) }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
        .task(id: files) {
            for file in files where peaks[file] == nil {
                peaks[file] = await LinkedWaveform.shared.peaks(file: model.directory.appendingPathComponent(file))
            }
        }
    }

    static func preload(_ model: ProjectModel) async {
        let project = model.content.inputs.project
        for file in project.sources.map(\.path) + (project.audioMix?.tracks ?? []).map(\.asset) {
            preloaded[file] = await LinkedWaveform.shared.peaks(file: model.directory.appendingPathComponent(file))
        }
    }

    private var tracks: [ProjectAudioTrack] {
        guard let row, model.timeline.audioRows.indices.contains(row) else { return [] }
        return model.timeline.audioRows[row]
    }

    private var files: [String] {
        guard row == nil else { return tracks.map(\.asset) }
        let used = Set(model.content.timeline.segments.map(\.sourceId))
        return model.content.inputs.project.sources.filter { used.contains($0.id) }.map(\.path)
    }

    private var sounds: [SoundMeter.Sound] {
        let peaks = peaks.isEmpty ? Self.preloaded : peaks, project = model.content.inputs.project
        guard row != nil else {
            let clips = Dictionary(grouping: model.content.timeline.segments, by: \.sourceId)
            return project.sources.compactMap { source in
                guard let clips = clips[source.id], let sound = peaks[source.path] else { return nil }
                return .init(spans: clips.compactMap { WaveformSpan($0) }, peaks: sound, level: project.audioMix?.camera ?? TrackLevel())
            }
        }
        return tracks.compactMap { track in
            guard let sound = peaks[track.asset] else { return nil }
            let length = Double(sound.count) / Double(LinkedWaveform.rate)
            return .init(spans: WaveformSpan.spans(of: track, duration: length, entries: model.content.map.entries), peaks: sound, level: track.level,
                         envelope: TrackEnvelope(track, duration: length, timeline: model.content.timeline))
        }
    }
}

/// What is set once for a sound clip: where it may be published, its start and its fades.
struct MixerTrackDetails: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    /// Off where the fades are shown next to it.
    var fades = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(track.name).font(.callout.weight(.semibold)).lineLimit(1)
            platforms
            if fades { ClipFadeControls(title: "Fades", value: track.fades, base: model.base) { fades, base in
                edit(base) { $0.fades = fades.fadeIn == 0 && fades.fadeOut == 0 ? nil : fades }
            }
            .help("Fades follow the original recording boundaries, including for a linked microphone.") }
            HStack {
                Text("Starts at").font(.caption)
                TextField("Seconds", value: Binding(get: { track.offset }, set: { seconds in
                    guard seconds.isFinite else { return }
                    edit(model.base) { $0.offset = seconds }
                }), format: .number.precision(.fractionLength(0...4))).frame(width: 64)
                Text("s").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if track.trimIn != nil || track.trimOut != nil {
                    Button("Reset Trim") { edit(model.base) { $0.trimIn = nil; $0.trimOut = nil } }
                }
                Button("Remove") { model.timeline.changeMix(base: model.base) { $0.tracks.removeAll { $0.id == track.id } } }
            }
            .controlSize(.small)
            if let credit = track.attribution, !credit.isEmpty { Text(credit).font(.caption).textSelection(.enabled) }
        }
        .disabled(model.timeline.committing)
    }

    private var platforms: some View {
        let options = [("youtube", "YouTube"), ("instagram", "Instagram"), ("tiktok", "TikTok")]
        let allowed = track.licensedPlatforms ?? options.map { $0.0 }
        return HStack {
            ForEach(options, id: \.0) { id, title in
                Toggle(title, isOn: Binding(get: {
                    allowed.contains(id) && (track.platforms ?? allowed).contains(id)
                }, set: { enabled in
                    var selected = Set(track.platforms ?? allowed)
                    if enabled { selected.insert(id) } else { selected.remove(id) }
                    let result = allowed.filter(selected.contains)
                    edit(model.base) { $0.platforms = result }
                })).disabled(!allowed.contains(id))
            }
        }
        .font(.caption)
    }

    private func edit(_ base: EditBase, _ change: (inout ProjectAudioTrack) -> Void) {
        model.timeline.changeMix(base: base) { mix in
            if let index = mix.tracks.firstIndex(where: { $0.id == track.id }) { change(&mix.tracks[index]) }
        }
    }
}
