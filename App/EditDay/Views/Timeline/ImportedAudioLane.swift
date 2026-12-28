import AVFoundation
import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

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
                            .overlay(alignment: .leading) {
                                if editable { grips(span, left: left, right: right) } else { Color.clear.contentShape(Rectangle()).gesture(rowGesture) }
                            }
                            .overlay { volumeLine(span, left: left, size: CGSize(width: right - left, height: geo.size.height)) }
                            .overlay {
                                RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(model.timeline.selection.contains(.audio(track.id)) ? Color.primary : .clear, lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                            .contentShape(Rectangle())
                            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                                guard !model.timeline.committing else { return }
                                saveVolume(VolumeLine.adding(at: tap.location.x, to: track, span: span, from: viewport.time(at: left),
                                                             scale: viewport.pixelsPerSecond), base: model.base)
                            })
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

    private func volumeLine(_ span: WaveformSpan, left: Double, size: CGSize) -> some View {
        VolumeLine(model: model, track: shown, span: span, duration: knownDuration, scale: viewport.pixelsPerSecond,
                   from: viewport.time(at: left), size: size, selected: model.timeline.selection.contains(.audio(track.id)), save: saveVolume)
            .opacity(track.level.muted ? 0.4 : 1)
    }

    private func saveVolume(_ curve: VolumeCurve, base: EditBase) {
        var edited = track
        edited.volumeKeyframes = curve.stored
        commit(edited, base: base)
    }

    /// Move gesture over the whole span, trim grips at its true ends (not where the view or the video clips it).
    private func grips(_ span: WaveformSpan, left: Double, right: Double) -> some View {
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
    private func waveform(_ span: WaveformSpan, left: Double, right: Double, height: Double) -> some View {
        let dim = track.level.muted
        let scale = viewport.pixelsPerSecond
        let origin = viewport.x(at: span.range.lowerBound)
        let peaks = peaks.isEmpty ? Self.preloaded[track.asset]?.peaks ?? [] : peaks
        return SoundShape(span: span, peaks: peaks, scale: scale, from: span.range.lowerBound + (left - origin) / scale, opacity: dim ? 0.2 : 0.7)
    }

    private var spans: [WaveformSpan] {
        WaveformSpan.spans(of: shown, duration: knownDuration, entries: model.content.map.entries)
    }
}
