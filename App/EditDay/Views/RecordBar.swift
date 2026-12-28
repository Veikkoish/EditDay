import EditDayCore
import EditDayMedia
import EditDayPipeline
import SwiftUI

/// Record a voice-over onto its own audio track: pick an input, press Record, 3-2-1, speak, Stop.
struct RecordBar: View {
    let model: ProjectModel

    var body: some View {
        let voice = model.voice
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                // The input cannot change during a take, and its buttons need the room.
                if !voice.isBusy {
                    Picker("Input", selection: Binding(get: { voice.selectedDeviceID }, set: { voice.selectedDeviceID = $0 })) {
                        Text("System default").tag(String?.none)
                        ForEach(voice.devices) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .labelsHidden().frame(maxWidth: 220)
                    .help("Audio input to record from")
                }
                button(voice)
                status(voice)
            }
            if !voice.isBusy {
                Toggle("Leave out speakers", isOn: Binding(get: { voice.withoutSpeakers }, set: { voice.withoutSpeakers = $0 }))
                    .toggleStyle(.checkbox)
                    .help("Records your voice without what the Mac's speakers play. With headphones on it changes nothing.")
            }
            if let message = voice.errorMessage {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    if voice.saveFailed {
                        Button("Discard", systemImage: "trash", role: .destructive) { voice.discard() }
                            .help("Throw the take away")
                    }
                }
            }
        }
        .controlSize(.small)
        .onAppear { voice.refreshDevices() }
    }

    @ViewBuilder private func button(_ voice: VoiceRecording) -> some View {
        switch voice.phase {
        case .idle:
            Button("Record", systemImage: "record.circle") { start(voice) }
                .disabled(model.content.map.entries.isEmpty)
                .help("Record a voice-over from the playhead onto a new audio track")
        case .countdown:
            Button("Cancel") { voice.stop() }
        case .recording:
            Button("Pause", systemImage: "pause.fill") { voice.pause() }
                .help("Pause the take; then resume from its end or replace from the playhead")
            Button("Stop", systemImage: "stop.fill") { voice.stop() }.buttonStyle(.borderedProminent)
                .help("End the take and add it to a new audio track")
        case .paused:
            Button("Resume", systemImage: "record.circle") { voice.resume() }
                .help("Continue recording from the end of the take")
            Button("Replace", systemImage: "arrow.triangle.2.circlepath") { voice.replace() }
                .help("Record from the playhead, replacing what the take has there")
            Button("Done", systemImage: "checkmark") { voice.stop() }.buttonStyle(.borderedProminent)
                .help("Add the take to a new audio track")
        case .saving:
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder private func status(_ voice: VoiceRecording) -> some View {
        switch voice.phase {
        case .countdown(let n): Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(.orange)
        case .recording:
            Text(Duration.seconds(voice.elapsed), format: .time(pattern: .minuteSecond)).font(.caption.monospacedDigit()).foregroundStyle(.red)
        case .paused:
            Text("Paused · " + Duration.seconds(voice.takeLength).formatted(.time(pattern: .minuteSecond)))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        default: EmptyView()
        }
    }

    private func start(_ voice: VoiceRecording) {
        voice.refreshDevices()
        model.playback.pause()
        let playback = model.playback
        voice.begin(go: { from in
            // Playback runs while recording so the voice lines up with the picture.
            let at = from ?? playback.time
            playback.seek(to: at)
            if !playback.isPlaying { playback.togglePlay() }
            return at
        }, halt: {
            playback.pause()
        }, save: { [model] file, time in
            let base = model.base
            return await model.commit { session throws(PipelineError) in
                try await session.importAudio(file: file, referenceSource: nil, expected: base,
                                              name: ProjectAudioTrack.voiceOverName, startOffset: time, voice: true)
            }
        })
    }
}
