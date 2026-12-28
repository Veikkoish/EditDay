import EditDayCore
import EditDayPipeline
import SwiftUI

/// Goes down while somebody speaks: a switch, and how much. For one sound (inspector) or a row of them (Mixer).
struct DuckControl: View {
    let name: String
    let duck: AudioDuck?
    /// What to know about the speech in this video.
    var note: String?
    var still = false
    let base: () -> EditBase
    /// dB; nil = off.
    let save: (Double?, EditBase) -> Void
    @State private var draft: Double?
    @State private var started: EditBase?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StillSwitch(name: "Lower under speech", isOn: duck != nil, still: still) { save($0 ? AudioDuck.standard : nil, base()) }
                .help("\(name) goes down while somebody speaks and comes back in the pauses")
            if let duck {
                let by = draft ?? duck.by
                InspectorSlider(title: "By", value: by, range: AudioDuck.range, text: "\(by.formatted(.number.precision(.fractionLength(0...1)))) dB", still: still,
                                change: { value in
                    if started == nil { started = base() }
                    draft = value.rounded()
                }, end: {
                    if let draft, draft != duck.by { save(draft, started ?? base()) } else { draft = nil }
                    started = nil
                })
                if let note {
                    Text(note.prefix(1).uppercased() + note.dropFirst() + ".").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: duck) { draft = nil }
        // A save that failed goes back to what is stored.
        .onChange(of: enabled) { if enabled { draft = nil } }
    }
}

/// A small switch with its name in front. AppKit's own does not draw in snapshots.
struct StillSwitch: View {
    let name: String
    let isOn: Bool
    var still = false
    let set: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.caption)
            Spacer()
            if still {
                Capsule().fill(isOn ? Surface.accent : Color.secondary.opacity(0.4)).frame(width: 26, height: 15)
                    .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).padding(2) }
            } else {
                Toggle(name, isOn: Binding(get: { isOn }, set: { set($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .accessibilityLabel(name)
            }
        }
    }
}

/// Speech and music in the inspector of a sound: which of the two it is, and whether it goes down.
struct SpeechSection: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    var still = false
    let edit: (EditBase, (inout ProjectAudioTrack) -> Void) -> Void

    var body: some View {
        InspectorSection("Speech") {
            StillSwitch(name: "This is a voice", isOn: track.isVoice, still: still) { on in edit(model.base) { $0.voice = on } }
                .help("Music that is lowered under speech goes down under a voice")
            if !track.isVoice {
                DuckControl(name: track.name, duck: track.duck, note: model.duckNote, still: still, base: { model.base }) { by, base in
                    edit(base) { $0.setDuck(by) }
                }
            }
        }
        .disabled(model.timeline.committing)
    }
}

/// The volume at the playhead. Moving the slider sets a point there; the points themselves are on the timeline.
struct VolumePointsSection: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    var still = false
    /// Fixed time, for snapshots.
    var now: Double?
    let edit: (EditBase, (inout ProjectAudioTrack) -> Void) -> Void
    @State private var draft: Double?
    /// The moment the slider was taken hold of: playing on must not move the point.
    @State private var held: (time: Double, base: EditBase)?

    var body: some View {
        let curve = VolumeCurve(track.volumeKeyframes), count = curve.keys.count
        InspectorSection("Volume over time") {
            if let at = held?.time ?? recordingTime {
                let gain = draft ?? curve.gainDB(at: at)
                InspectorSlider(title: "Here", value: gain, range: VolumeCurve.bottom...0, text: VolumeLine.text(gain.rounded()), still: still, change: { value in
                    if held == nil { held = (at, model.base); model.playback.pause() }
                    draft = value.rounded()
                }, end: {
                    if let draft, let held { edit(held.base) { $0.volumeKeyframes = curve.setting(draft, at: held.time).stored } }
                    (draft, held) = (nil, nil)
                })
                .help("Sets a volume point at the playhead, on top of the level")
            } else {
                note("Move the playhead over this sound to set its volume there.")
            }
            HStack(spacing: 8) {
                note(count == 0 ? "Double-click the sound on the timeline to add a point." : count == 1 ? "1 point" : "\(count) points")
                Spacer(minLength: 0)
                if count > 0 { Button("Remove All") { edit(model.base) { $0.volumeKeyframes = nil } }.controlSize(.small) }
            }
        }
        .disabled(model.timeline.committing)
    }

    private var recordingTime: Double? {
        var known = track
        if known.sourceDuration == nil { known.sourceDuration = model.timeline.audioDurations[track.id] }
        return known.recordingTime(atOutput: now ?? model.playback.time, map: model.content.map)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

extension ProjectAudioTrack {
    mutating func setDuck(_ by: Double?) {
        guard let by else { duck = nil; return }
        var next = duck ?? AudioDuck()
        next.by = by
        duck = next
    }
}

extension ProjectModel {
    /// Why ducking may not do what one expects here.
    var duckNote: String? { content.duckNote.map { $0.replacing("ducking: ", with: "") } }
}
