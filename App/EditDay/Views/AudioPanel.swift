import AppKit
import EditDayMedia
import EditDayPipeline
import SwiftUI
import UniformTypeIdentifiers

/// What the Audio tab looks for.
enum SoundTab: String, CaseIterable, Identifiable {
    case music = "Music", effects = "Sound Effects"
    var id: String { rawValue }
}

/// The Audio tab: the music folder or sound effects, and the project's audio actions.
struct AudioPanel: View {
    let model: ProjectModel
    @AppStorage("mediaBrowseFolder") private var browseFolder = ""
    @AppStorage("audioPanelTab") private var tab = SoundTab.music
    @State private var addingAudio = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SegmentedBar(options: SoundTab.allCases, selection: $tab) { $0.rawValue }
            switch tab {
            case .music: MusicBrowser(model: model).frame(maxHeight: .infinity)
            case .effects: SoundEffectPanel(model: model).frame(maxHeight: .infinity)
            }
            RecordBar(model: model)
            HStack(spacing: 6) {
                Button("Add Audio…") { chooseAudio(align: false) }
                    .help("Import a music or voice-over file onto its own audio track")
                Button("Align Mic…") { chooseAudio(align: true) }
                    .disabled(model.content.map.entries.isEmpty)
                    .help("Import a separate mic recording and line it up with the camera audio automatically")
                Button("Mixer") { model.panels.show(.mixer) }.help("Levels of every sound row (⌘9)")
                if addingAudio { ProgressView().controlSize(.small) }
            }
            .controlSize(.small)
        }
        .padding(8)
    }

    private func chooseAudio(align: Bool) {
        guard !addingAudio else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        if !browseFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: browseFolder) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let time = model.playback.time
        let entries = model.content.map.entries
        let current = entries.first(where: { $0.outputStart <= time && time < $0.outputEnd }) ?? entries.last
        let reference = align ? current?.sourceId : nil
        let base = model.base
        addingAudio = true
        Task {
            let added = await model.commit { session throws(PipelineError) in
                try await session.importAudio(file: file, referenceSource: reference, expected: base)
            }
            addingAudio = false
            if added, reference != nil, model.content.inputs.project.audioMix?.camera.muted == false {
                model.statusLine = "Mic lined up. Mute the camera in the Mixer, or the voice plays twice."
            }
        }
    }
}
