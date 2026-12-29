import EditDayCore
import EditDayPipeline
import SwiftUI

/// The Mixer panel: one card per sound row of the timeline, then the loudness of the export.
struct Mixer: View {
    let model: ProjectModel
    /// Snapshots draw plain sliders: ImageRenderer cannot render AppKit-backed controls.
    var still = false
    /// Meter time for snapshots.
    var now: Double?
    /// Heard alone; only while the panel is open.
    @State private var solo: AudioSolo?
    private var mix: ProjectAudio { model.content.inputs.project.audioMix ?? ProjectAudio() }

    var body: some View {
        if still { content } else { ScrollView { content } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                let timeline = model.timeline
                MixerRow(name: "Camera", label: "A1", level: mix.camera, solo: solo.map { $0 == .camera }, still: still,
                         meter: MixerMeter(model: model, row: nil, now: now), base: { model.base }) { level, base in
                    update(base) { $0.camera = level }
                } toggleSolo: { toggle(.camera) } more: { EmptyView() } duck: { EmptyView() }
                ForEach(Array(timeline.audioRows.enumerated()), id: \.element.first?.id) { index, tracks in
                    let ids = Set(tracks.map(\.id))
                    MixerRow(name: name(tracks), label: "A\(index + 2)", level: level(tracks), solo: solo.map { $0 == .tracks(ids) }, still: still,
                             meter: MixerMeter(model: model, row: index, now: now), base: { model.base }) { level, base in
                        update(base) { mix in
                            if level.muted != tracks.allSatisfy(\.level.muted) {
                                for id in ids { mix = mix.updatingTrack(id, muted: level.muted) }
                            } else { mix = mix.movingRow(ids, toGainDB: level.gainDB) }
                        }
                    } toggleSolo: { toggle(.tracks(ids)) } more: {
                        ForEach(tracks) { MixerTrackDetails(model: model, track: $0) }
                    } duck: {
                        let music = tracks.filter { !$0.isVoice }
                        if !music.isEmpty {
                            DuckControl(name: name(music), duck: music.lazy.compactMap(\.duck).first, note: model.duckNote, still: still, base: { model.base }) { by, base in
                                update(base) { mix in
                                    for i in mix.tracks.indices where music.contains(where: { $0.id == mix.tracks[i].id }) { mix.tracks[i].setDuck(by) }
                                }
                            }
                        }
                    }
                }
            }
            .disabled(model.timeline.committing)
            if mix.tracks.isEmpty {
                Text("Music, voice-overs and separate microphones appear here.").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            voice
            MixerLoudness(chosen: mix.loudness, automatic: model.content.inputs.audio.integratedLUFS, still: still, base: { model.base }) { value, base in
                update(base) { $0.loudness = value }
            }
            .disabled(model.timeline.committing)
            Text("M mutes a row. S plays only that row while you listen; the export does not change.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.timeline.audioRows.map { Set($0.map(\.id)) }) { _, rows in
            if case .tracks(let ids) = solo, !rows.contains(ids) { solo = nil }
        }
        .onChange(of: solo) { model.hearOnly(solo) }
        .onDisappear { model.hearOnly(nil) }
    }

    private var voice: some View {
        VoiceEnhanceControl(amount: mix.enhancement, maker: model.voiceEnhancer, still: still, base: { model.base }, save: { amount, base in
            update(base) { $0.voiceEnhance = amount }
        })
        .disabled(model.timeline.committing)
    }

    private func toggle(_ row: AudioSolo) { solo = solo == row ? nil : row }

    private func name(_ tracks: [ProjectAudioTrack]) -> String {
        let first = (tracks.first?.name).map { ($0 as NSString).deletingPathExtension } ?? ""
        return tracks.count > 1 ? "\(first) + \(tracks.count - 1) more" : first
    }

    private func level(_ tracks: [ProjectAudioTrack]) -> TrackLevel {
        var level = TrackLevel()
        level.gainDB = mix.rowGainDB(Set(tracks.map(\.id)))
        level.muted = tracks.allSatisfy(\.level.muted)
        return level
    }

    private func update(_ base: EditBase, _ change: (inout ProjectAudio) -> Void) {
        model.timeline.changeMix(base: base, change)
    }
}

/// One row: name, M, S, level and meter. The slider shows the value while it is dragged and saves once, on release.
struct MixerRow<Meter: View, More: View, Duck: View>: View {
    let name: String
    let label: String
    let level: TrackLevel
    /// Nil while nothing plays alone; else whether this row does.
    let solo: Bool?
    var still = false
    let meter: Meter
    /// The state an edit starts from, read when the drag begins.
    let base: () -> EditBase
    let save: (TrackLevel, EditBase) -> Void
    let toggleSolo: () -> Void
    @ViewBuilder let more: () -> More
    @ViewBuilder let duck: () -> Duck
    @State private var showMore = false

    private var silent: Bool { solo.map { !$0 } ?? level.muted }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle).help(name)
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if More.self != EmptyView.self {
                    IconButton("ellipsis", help: "Start, fades and platforms of \(name)") { showMore = true }
                        .popover(isPresented: $showMore) {
                            VStack(alignment: .leading, spacing: 12) { more() }.padding(16).frame(width: 320)
                        }
                }
                key("M", on: level.muted, color: .red, help: level.muted ? "Unmute \(name)" : "Mute \(name)") {
                    var changed = level
                    changed.muted.toggle()
                    save(changed, base())
                }
                key("S", on: solo == true, color: Surface.accent, help: solo == true ? "Hear everything again" : "Hear only \(name)", action: toggleSolo)
            }
            LevelSlider(name: name, level: level, still: still, base: base, save: save)
            meter
            duck()
        }
        .padding(12)
        .background(Surface.raised, in: RoundedRectangle(cornerRadius: 8))
        .opacity(silent ? 0.6 : 1)
    }

    private func key(_ title: String, on: Bool, color: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(on ? AnyShapeStyle(color) : AnyShapeStyle(.primary))
                .frame(width: 28, height: 28)
                .background(on ? color.opacity(0.2) : .primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A level from −60 to 0 dB. Shows the value while it is dragged and saves once, on release.
struct LevelSlider: View {
    let name: String
    let level: TrackLevel
    var still = false
    let base: () -> EditBase
    let save: (TrackLevel, EditBase) -> Void
    @State private var dragged: Double?
    @State private var started: EditBase?
    /// Off while an edit is saved.
    @Environment(\.isEnabled) private var enabled

    private var gain: Double { dragged ?? level.gainDB }

    var body: some View {
        HStack(spacing: 8) {
            if still { StillSlider(part: (gain + 60) / 60) } else {
                Slider(value: Binding { gain } set: { dragged = $0 }, in: -60...0) { editing in
                    if editing { started = base() } else { release() }
                }
                .controlSize(.small)
                .accessibilityLabel("Level of \(name)").help("Level of \(name), −60 to 0 dB")
            }
            Text(level.muted ? "muted" : gain <= -60 ? "−∞ dB" : "\(gain.formatted(.number.precision(.fractionLength(1)))) dB")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
        }
        .onChange(of: level) { dragged = nil }
        // A save that failed goes back to what is stored.
        .onChange(of: enabled) { if enabled { dragged = nil } }
    }

    private func release() {
        guard let value = dragged else { return }
        var changed = level
        changed.gainDB = (min(0, max(-60, value)) * 10).rounded() / 10
        if changed == level { dragged = nil } else { save(changed, started ?? base()) }
        started = nil
    }
}

/// A slider drawn in plain SwiftUI, for snapshots.
struct StillSlider: View {
    let part: Double

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 4)
                Capsule().fill(Surface.accent).frame(width: box.size.width * min(1, max(0, part)), height: 4)
                Circle().fill(.white).shadow(color: .black.opacity(0.3), radius: 1).frame(width: 14).offset(x: (box.size.width - 14) * min(1, max(0, part)))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 16)
    }
}

/// The loudness every export is brought to. Until it is chosen, quiet videos are raised and loud ones left alone.
private struct MixerLoudness: View {
    let chosen: Double?
    let automatic: Double
    var still = false
    let base: () -> EditBase
    let save: (Double?, EditBase) -> Void
    @State private var dragged: Double?
    @State private var started: EditBase?

    var body: some View {
        let range = ProjectAudio.loudnessRange, value = dragged ?? chosen ?? automatic
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Final loudness").font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                if chosen != nil { Button("Automatic") { save(nil, base()) }.buttonStyle(.link).font(.caption).help("Back to \(automatic.formatted()) LUFS") }
                Text("\(value.formatted(.number.precision(.fractionLength(0...1)))) LUFS").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if still { StillSlider(part: (value - range.lowerBound) / (range.upperBound - range.lowerBound)) } else {
                Slider(value: Binding { value } set: { dragged = ($0 * 2).rounded() / 2 }, in: range) { editing in
                    if editing { started = base() } else if let dragged {
                        if dragged != chosen { save(dragged, started ?? base()) }
                        self.dragged = nil
                        started = nil
                    }
                }
                .controlSize(.small).accessibilityLabel("Final loudness")
            }
            Text("Applied when you export. −14 suits YouTube, Instagram and TikTok.").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
