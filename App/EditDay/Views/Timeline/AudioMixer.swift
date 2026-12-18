import AVFoundation
import EditDayCore
import EditDayPipeline
import SwiftUI

struct AudioMixer: View {
    let model: ProjectModel
    private var mix: ProjectAudio { model.content.inputs.project.audioMix ?? ProjectAudio() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio mixer").font(.headline)
            Text("Export target: \(model.content.inputs.audio.integratedLUFS, format: .number) LUFS integrated, \(model.content.inputs.audio.truePeakDBTP, format: .number) dBTP ceiling.")
                .font(.caption).foregroundStyle(.secondary)
            levelRow("Camera", level: mix.camera) { level in update { $0.camera = level } }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(mix.tracks) { track in
                        Divider()
                        levelRow(track.name, level: track.level) { level in
                            editTrack(track.id) { $0.level = level }
                        }
                        platforms(track)
                        if let credit = track.attribution, !credit.isEmpty { Text(credit).font(.caption).textSelection(.enabled) }
                        HStack {
                            Text("Offset (seconds)")
                            TextField("Seconds", value: Binding(get: { track.offset }, set: { seconds in
                                guard seconds.isFinite else { return }
                                editTrack(track.id) { $0.offset = seconds }
                            }), format: .number.precision(.fractionLength(0...4)))
                                .frame(width: 76)
                            Spacer()
                            Button("Remove") { update { $0.tracks.removeAll { $0.id == track.id } } }
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(mix.tracks.count) * 148, 320))
        }
        .disabled(model.timeline.committing)
        .padding().frame(width: 375)
    }

    private func platforms(_ track: ProjectAudioTrack) -> some View {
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
                    editTrack(track.id) { $0.platforms = result }
                })).disabled(!allowed.contains(id))
            }
        }
        .font(.caption)
    }

    private func levelRow(_ name: String, level: TrackLevel, save: @escaping (TrackLevel) -> Void) -> some View {
        HStack {
            Text(name).lineLimit(1).help(name)
            Spacer()
            TextField("Gain", value: Binding(get: { level.gainDB }, set: { db in
                guard db.isFinite else { return }
                var changed = level
                changed.gainDB = min(0, max(-60, db))
                save(changed)
            }), format: .number.precision(.fractionLength(0...1))).frame(width: 45)
            Text("dB")
            Toggle("Mute", isOn: Binding(get: { level.muted }, set: { muted in
                var changed = level
                changed.muted = muted
                save(changed)
            }))
        }
    }

    private func editTrack(_ id: UUID, _ change: (inout ProjectAudioTrack) -> Void) {
        update { mix in
            if let index = mix.tracks.firstIndex(where: { $0.id == id }) { change(&mix.tracks[index]) }
        }
    }

    private func update(_ change: (inout ProjectAudio) -> Void) {
        let base = model.base
        var edited = mix
        change(&edited)
        guard edited != mix else { return }
        let value = edited
        model.timeline.commit { session throws(PipelineError) in
            try await session.setAudioMix(value, expected: base)
        }
    }
}

struct ImportedAudioLane: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    let viewport: TimelineViewport
    @State private var duration = 0.0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.teal.opacity(0.06)
                ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                    let left = max(0, viewport.x(at: span.lowerBound))
                    let right = min(geo.size.width, viewport.x(at: span.upperBound))
                    if right > left {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.teal.opacity(track.level.muted ? 0.15 : 0.48))
                            .frame(width: right - left)
                            .overlay(alignment: .leading) {
                                Text(track.name).font(.caption2).lineLimit(1).padding(.leading, 3)
                            }
                            .clipped().offset(x: left)
                    }
                }
            }
        }
        .task(id: track.asset) {
            let assets = model.directory.appendingPathComponent("assets/audio").resolvingSymlinksInPath()
            let file = model.directory.appendingPathComponent(track.asset).standardizedFileURL.resolvingSymlinksInPath()
            guard file.path.hasPrefix(assets.path + "/") else { duration = 0; return }
            let asset = AVURLAsset(url: file)
            let seconds = try? await asset.load(.duration).seconds
            if !Task.isCancelled { duration = seconds.flatMap { $0.isFinite ? $0 : nil } ?? 0 }
        }
    }

    private var spans: [Range<Double>] {
        guard duration > 0 else { return [] }
        let start = track.offset, end = start + duration
        guard let source = track.referenceSource else {
            let lo = max(0, start), hi = min(end, model.content.duration)
            return lo < hi ? [lo..<hi] : []
        }
        return model.content.map.entries.compactMap { clip in
            guard clip.sourceId == source else { return nil }
            let lo = max(start, clip.sourceIn), hi = min(end, clip.sourceOut)
            let shift = clip.outputStart - clip.sourceIn
            return lo < hi ? ((lo + shift)..<(hi + shift)) : nil
        }
    }
}
