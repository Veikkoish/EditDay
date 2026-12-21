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
                Picker("Input", selection: Binding(get: { voice.selectedDeviceID }, set: { voice.selectedDeviceID = $0 })) {
                    Text("System default").tag(String?.none)
                    ForEach(voice.devices) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden().frame(maxWidth: 220)
                .disabled(voice.isBusy)
                .help("Audio input to record from")
                button(voice)
                status(voice)
            }
            if let message = voice.errorMessage { Text(message).font(.caption).foregroundStyle(.red) }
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
            Button("Stop", systemImage: "stop.fill") { voice.stop() }.buttonStyle(.borderedProminent)
        case .saving:
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder private func status(_ voice: VoiceRecording) -> some View {
        switch voice.phase {
        case .countdown(let n): Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(.orange)
        case .recording:
            Text(Duration.seconds(voice.elapsed), format: .time(pattern: .minuteSecond)).font(.caption.monospacedDigit()).foregroundStyle(.red)
        default: EmptyView()
        }
    }

    private func start(_ voice: VoiceRecording) {
        voice.refreshDevices()
        model.playback.pause()
        let playback = model.playback
        let at = playback.time
        voice.begin(go: {
            // Playback runs while recording so the voice lines up with the picture.
            playback.seek(to: at)
            playback.togglePlay()
            return at
        }, save: { [model] file, time in
            playback.pause()
            let base = model.base
            _ = await model.commit { session throws(PipelineError) in
                try await session.importAudio(file: file, referenceSource: nil, expected: base,
                                              name: "Voice-over", startOffset: time)
            }
        })
    }
}
