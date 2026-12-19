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
                        ClipFadeControls(title: "Audio fades", value: track.fades, base: model.base) { fades, base in
                            var edited = mix
                            guard let index = edited.tracks.firstIndex(where: { $0.id == track.id }) else { return }
                            edited.tracks[index].fades = fades.fadeIn == 0 && fades.fadeOut == 0 ? nil : fades
                            let value = edited
                            Task {
                                _ = await model.commit { session throws(PipelineError) in try await session.setAudioMix(value, expected: base) }
                            }
                        }
                        .help("Fades follow the original recording boundaries, including for a linked microphone.")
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
            .frame(height: min(CGFloat(mix.tracks.count) * 205, 360))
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
    @State private var peaks: [UInt8] = []
    /// Durations and peaks loaded ahead of time for `--snapshot` (ImageRenderer does not run `.task`).
    @MainActor static var preloaded: [String: (duration: Double, peaks: [UInt8])] = [:]

    @MainActor static func preload(model: ProjectModel) async {
        for track in model.content.inputs.project.audioMix?.tracks ?? [] {
            let file = model.directory.appendingPathComponent(track.asset)
            let seconds = (try? await AVURLAsset(url: file).load(.duration).seconds) ?? 0
            preloaded[track.asset] = (seconds, await LinkedWaveform.shared.peaks(file: file))
        }
    }

    /// A stretch of the track on the output timeline and the track time at its left end.
    private struct Span { var range: Range<Double>; var audioAt: Double }

    var body: some View {
        let dim = track.level.muted
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.teal.opacity(0.06)
                ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                    let left = max(0, viewport.x(at: span.range.lowerBound))
                    let right = min(geo.size.width, viewport.x(at: span.range.upperBound))
                    if right > left {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.teal.opacity(dim ? 0.15 : 0.35))
                            .frame(width: right - left)
                            .overlay { waveform(span, left: left, right: right, height: geo.size.height) }
                            .clipped().offset(x: left)
                    }
                }
            }
        }
        .task(id: track.asset) {
            guard let file = assetFile else { duration = 0; peaks = []; return }
            let seconds = try? await AVURLAsset(url: file).load(.duration).seconds
            if !Task.isCancelled { duration = seconds.flatMap { $0.isFinite ? $0 : nil } ?? 0 }
            let values = await LinkedWaveform.shared.peaks(file: file)
            if !Task.isCancelled { peaks = values }
        }
    }

    private var assetFile: URL? {
        let assets = model.directory.appendingPathComponent("assets/audio").resolvingSymlinksInPath()
        let file = model.directory.appendingPathComponent(track.asset).standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(assets.path + "/") ? file : nil
    }

    /// Peak lines for one span, drawn in the span's own coordinates (the rounded rectangle is offset to `left`).
    private func waveform(_ span: Span, left: Double, right: Double, height: Double) -> some View {
        let dim = track.level.muted
        let scale = viewport.pixelsPerSecond
        let origin = viewport.x(at: span.range.lowerBound)
        let rate = Double(LinkedWaveform.rate)
        let peaks = peaks.isEmpty ? Self.preloaded[track.asset]?.peaks ?? [] : peaks
        return Canvas { context, size in
            guard !peaks.isEmpty, scale > 0 else { return }
            let mid = size.height / 2
            var path = Path()
            for x in stride(from: 0, to: size.width, by: 2) {
                let t = span.audioAt + (left + x - origin) / scale
                let a = max(0, Int(t * rate))
                let b = min(peaks.count, Int(ceil(t * rate + 2 / scale * rate)))
                guard a < b, let peak = peaks[a..<b].max() else { continue }
                let h = max(0.5, sqrt(Double(peak) / 255) * mid)
                path.move(to: CGPoint(x: x, y: mid - h))
                path.addLine(to: CGPoint(x: x, y: mid + h))
            }
            context.stroke(path, with: .color(.white.opacity(dim ? 0.2 : 0.7)), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }

    private var spans: [Span] {
        let duration = duration > 0 ? duration : Self.preloaded[track.asset]?.duration ?? 0
        guard duration > 0 else { return [] }
        let start = track.offset, end = start + duration
        guard let source = track.referenceSource else {
            let lo = max(0, start), hi = min(end, model.content.duration)
            return lo < hi ? [Span(range: lo..<hi, audioAt: lo - start)] : []
        }
        return model.content.map.entries.compactMap { clip in
            guard clip.sourceId == source else { return nil }
            let lo = max(start, clip.sourceIn), hi = min(end, clip.sourceOut)
            let shift = clip.outputStart - clip.sourceIn
            return lo < hi ? Span(range: (lo + shift)..<(hi + shift), audioAt: lo - start) : nil
        }
    }
}
