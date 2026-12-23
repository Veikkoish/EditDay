import AVFoundation
import AppKit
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
                            if track.trimIn != nil || track.trimOut != nil {
                                Button("Reset trim") { editTrack(track.id) { $0.trimIn = nil; $0.trimOut = nil } }
                            }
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
    let row: Int
    /// Rows the running drag has moved it down (negative = up).
    @State private var rowsMoved = 0
    @State private var duration = 0.0
    @State private var peaks: [UInt8] = []
    /// Running drag on an unlinked track (music, voice-over): body moves it, the ends trim it.
    @State private var drag: (kind: DragKind, seconds: Double)?
    @State private var dragBase: EditBase?
    /// This gesture moves the whole selection, so the timeline model runs it.
    @State private var draggingGroup = false
    enum DragKind { case move, trimIn, trimOut }
    private let handleWidth = 7.0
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

    /// The track as it would be after the running drag.
    private var shown: ProjectAudioTrack {
        if let delta = model.timeline.groupDelta(of: .audio(track.id)) {
            return Self.applying(.move, seconds: delta, to: track, duration: knownDuration)
        }
        guard let drag else { return track }
        return Self.applying(drag.kind, seconds: drag.seconds, to: track, duration: knownDuration)
    }
    private var knownDuration: Double { duration > 0 ? duration : Self.preloaded[track.asset]?.duration ?? 0 }
    /// Linked microphone tracks follow their camera clips and are positioned in the mixer only.
    private var editable: Bool { track.referenceSource == nil }

    /// Pure edit of a track by a drag of `seconds` (frame-snapped by the caller).
    static func applying(_ kind: DragKind, seconds dt: Double, to track: ProjectAudioTrack, duration: Double) -> ProjectAudioTrack {
        var t = track
        let minimum = 0.1
        let lo = track.trimIn ?? 0
        let hi = min(duration, track.trimOut ?? duration)
        switch kind {
        case .move: t.offset = track.offset + dt
        case .trimIn: t.trimIn = min(max(0, lo + dt), max(0, hi - minimum))
        case .trimOut: t.trimOut = max(min(duration, hi + dt), lo + minimum)
        }
        if let v = t.trimIn, v <= 1e-6 { t.trimIn = nil }
        if let v = t.trimOut, duration > 0, v >= duration - 1e-6 { t.trimOut = nil }
        return t
    }

    var body: some View {
        let dim = track.level.muted
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                    let left = max(0, viewport.x(at: span.range.lowerBound))
                    let right = min(geo.size.width, viewport.x(at: span.range.upperBound))
                    if right > left {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Lane.audio.opacity(dim ? 0.15 : 0.35))
                            .frame(width: right - left)
                            .overlay { waveform(span, left: left, right: right, height: geo.size.height) }
                            .clipped()
                            .overlay {
                                RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(model.timeline.selection.contains(.audio(track.id)) ? Color.primary : .clear, lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                            .overlay(alignment: .leading) {
                                if editable { grips(span, left: left, right: right) } else { Color.clear.contentShape(Rectangle()).gesture(rowGesture) }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.timeline.click(.audio(track.id))
                            }
                            .contextMenu { ClipMenu(timeline: model.timeline, target: .audio(track.id)) }
                            .offset(x: left, y: Double(rowsMoved) * model.timeline.rowStride)
                    }
                }
            }
        }
        .task(id: track.asset) {
            guard let file = assetFile else { duration = 0; peaks = []; return }
            let seconds = try? await AVURLAsset(url: file).load(.duration).seconds
            if !Task.isCancelled {
                duration = seconds.flatMap { $0.isFinite ? $0 : nil } ?? 0
                if duration > 0 { model.timeline.audioDurations[track.id] = duration }
            }
            let values = await LinkedWaveform.shared.peaks(file: file)
            if !Task.isCancelled { peaks = values }
        }
    }

    /// Move gesture over the whole span, trim grips at its true ends (not where the view or the video clips it).
    private func grips(_ span: Span, left: Double, right: Double) -> some View {
        let t = shown
        let trueStart = t.offset + (t.trimIn ?? 0)
        let trueEnd = t.offset + min(knownDuration, t.trimOut ?? knownDuration)
        // A grip exists only where the span really begins/ends, not where the view or the video clips it.
        let startsHere = trueStart >= 0 && abs(viewport.x(at: trueStart) - left) < 0.5
        let endsHere = abs(viewport.x(at: trueEnd) - right) < 0.5
        return ZStack(alignment: .leading) {
            Color.clear.contentShape(Rectangle()).gesture(dragGesture(.move))
                .frame(width: right - left)
            if startsHere {
                Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 3)
                    .frame(width: handleWidth).contentShape(Rectangle()).gesture(dragGesture(.trimIn))
                    .accessibilityElement().accessibilityIdentifier("audio-trim-in").accessibilityLabel("Trim audio start")
                    .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            }
            if endsHere {
                Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 3)
                    .frame(width: handleWidth).contentShape(Rectangle()).gesture(dragGesture(.trimOut))
                    .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .offset(x: right - left - handleWidth)
                    .accessibilityElement().accessibilityIdentifier("audio-trim-out").accessibilityLabel("Trim audio end")
            }
        }
        .frame(width: right - left, alignment: .leading)
    }

    private func dragGesture(_ kind: DragKind) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                if kind == .move, drag == nil, !draggingGroup {
                    draggingGroup = !model.timeline.dragGroup(for: .audio(track.id)).isEmpty
                }
                if draggingGroup {
                    model.timeline.dragChanged(.audio(track.id), edge: nil, translation: value.translation)
                    return
                }
                if drag == nil {
                    dragBase = model.base
                    model.timeline.click(.audio(track.id))
                    model.playback.pause()
                    if kind != .move { model.playback.beginTrim() }
                }
                let frames = model.timeline.frames
                var dt = value.translation.width / viewport.pixelsPerSecond
                if model.timeline.snap && !NSEvent.modifierFlags.contains(.option) {
                    let targets = model.timeline.snapTargets(excluding: [.audio(track.id)])
                    let tolerance = min(0.25, 7 / viewport.pixelsPerSecond)
                    let start = track.offset + (track.trimIn ?? 0)
                    let end = track.offset + min(knownDuration, track.trimOut ?? knownDuration)
                    switch kind {
                    case .move:
                        dt = TimelineSnap.moveStart(start + dt, duration: end - start,
                                                    to: targets, tolerance: tolerance) - start
                    case .trimIn:
                        dt = TimelineSnap.snap(start + dt, to: targets, tolerance: tolerance) - start
                    case .trimOut:
                        dt = TimelineSnap.snap(end + dt, to: targets, tolerance: tolerance) - end
                    }
                }
                drag = (kind, (dt * frames.fps).rounded() / frames.fps)
                if kind == .move { followRow(value.translation.height) } else {
                    let t = shown, cut = kind == .trimIn ? t.trimIn ?? 0 : min(knownDuration, t.trimOut ?? knownDuration)
                    model.playback.showTrim(at: t.offset + cut - (kind == .trimOut ? frames.seconds(1) : 0))
                }
            }
            .onEnded { _ in
                if draggingGroup {
                    draggingGroup = false
                    model.timeline.dragEnded()
                    return
                }
                defer {
                    drag = nil; dragBase = nil; rowsMoved = 0; model.timeline.draggedAudio = nil
                    if !model.timeline.committing { model.playback.endTrim() }
                }
                guard let drag, let base = dragBase, drag.seconds != 0 || rowsMoved != 0 else { return }
                let edited = Self.applying(drag.kind, seconds: drag.seconds, to: track, duration: knownDuration)
                if rowsMoved != 0 {
                    model.timeline.placeAudio(edited, row: row + rowsMoved, base: base)
                } else { commit(edited, base: base) }
            }
    }

    /// Linked sound keeps its place under the picture, so dragging it only changes its track.
    private var rowGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                if dragBase == nil { dragBase = model.base; model.timeline.click(.audio(track.id)) }
                followRow(value.translation.height)
            }
            .onEnded { value in
                defer { dragBase = nil; rowsMoved = 0; model.timeline.draggedAudio = nil }
                if rowsMoved != 0, let base = dragBase {
                    model.timeline.placeAudio(track, row: row + rowsMoved, base: base)
                } else if abs(value.translation.width) > 20 {
                    model.statusLine = "This audio follows its V1 clip. Move the clip and the sound moves with it."
                }
            }
    }

    private func followRow(_ height: Double) {
        model.timeline.draggedAudio = track.id
        let step = Int((height / model.timeline.rowStride).rounded())
        rowsMoved = max(0, min(model.timeline.audioRows.count, row + step)) - row
    }

    private func commit(_ edited: ProjectAudioTrack, base: EditBase) {
        guard edited != track, var mix = model.content.inputs.project.audioMix,
              let index = mix.tracks.firstIndex(where: { $0.id == track.id }) else { return }
        var updated = edited
        if updated.sourceDuration == nil, knownDuration.isFinite, knownDuration > 0 {
            updated.sourceDuration = knownDuration
        }
        mix.tracks[index] = updated
        let value = mix
        model.timeline.commit { session throws(PipelineError) in
            try await session.setAudioMix(value, expected: base)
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
            context.stroke(path, with: .color(Color.primary.opacity(dim ? 0.2 : 0.7)), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }

    private var spans: [Span] {
        let duration = knownDuration
        guard duration > 0 else { return [] }
        let track = shown
        let start = track.offset, end = start + duration
        guard let source = track.referenceSource else {
            let lo = max(0, start + (track.trimIn ?? 0)), hi = start + min(duration, track.trimOut ?? duration)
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
