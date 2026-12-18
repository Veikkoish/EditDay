import EditDayCore
import EditDayPipeline
import SwiftUI

/// Track header controls for one imported audio track: mute and a -60...0 dB slider.
/// The slider previews while dragging (no history) and commits ONE strict `setAudioMix` on release, from the
/// base and mix captured when the drag started.
struct TrackLevelControl: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    /// Snapshots draw a plain slider: ImageRenderer cannot render AppKit-backed controls.
    var still = false
    @State private var preview: Double?
    @State private var start: (base: EditBase, mix: ProjectAudio)?

    private var gain: Double { preview ?? track.level.gainDB }

    var body: some View {
        HStack(spacing: 4) {
            Button { toggleMute() } label: {
                Image(systemName: track.level.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 14)
                    .foregroundStyle(track.level.muted ? Color.red : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(track.level.muted ? "Unmute " + track.name : "Mute " + track.name)
            if still {
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 3)
                    Capsule().fill(Color.accentColor).frame(width: 72 * (gain + 60) / 60, height: 3)
                    Circle().fill(.white).frame(width: 9, height: 9).offset(x: (72 - 9) * (gain + 60) / 60)
                }
                .frame(width: 72)
            } else {
                Slider(value: Binding(get: { gain }, set: { preview = $0 }), in: -60...0) { editing in
                    if editing { begin() } else { release() }
                }
                .controlSize(.mini).frame(width: 72)
                .disabled(track.level.muted)
                .help("Volume of " + track.name + " (-60 to 0 dB)")
            }
            Text(gain <= -60 ? "-∞" : String(format: "%.0f", gain))
                .font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
        }
        .padding(.horizontal, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func begin() {
        start = (model.base, model.content.inputs.project.audioMix ?? ProjectAudio())
    }

    private func release() {
        defer { start = nil }
        guard let start, let value = preview else { preview = nil; return }
        let edited = start.mix.updatingTrack(track.id, gainDB: value)
        guard edited != start.mix else { preview = nil; return }
        commit(edited, base: start.base)
    }

    private func toggleMute() {
        let mix = model.content.inputs.project.audioMix ?? ProjectAudio()
        commit(mix.updatingTrack(track.id, muted: !track.level.muted), base: model.base)
    }

    private func commit(_ mix: ProjectAudio, base: EditBase) {
        Task {
            _ = await model.commit { session throws(PipelineError) in try await session.setAudioMix(mix, expected: base) }
            preview = nil
        }
    }
}
