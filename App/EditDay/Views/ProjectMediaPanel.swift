import AppKit
import SwiftUI
import EditDayPipeline
import UniformTypeIdentifiers

struct ProjectMediaPanel: View {
    let model: ProjectModel
    @Environment(AppModel.self) private var app: AppModel?
    @AppStorage("mediaBrowseFolder") private var browseFolder = ""
    @State private var images: [URL] = []

    @State private var addingAudio = false
    @State private var showMixer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MusicBrowser(model: model)
                .frame(minHeight: 180, maxHeight: .infinity)
            Button("Add Audio Track…") { chooseAudio(align: false) }
            Button("Align Microphone…") { chooseAudio(align: true) }
                .disabled(model.content.map.entries.isEmpty)
            Button("Audio Mixer…") { showMixer = true }
                .popover(isPresented: $showMixer) { AudioMixer(model: model) }
            if addingAudio { ProgressView().controlSize(.small) }
            Divider()
            HStack {
                Text("Media").font(.headline)
                Spacer()
                Menu {
                    Button("Choose Default Browse Folder…") { chooseFolder() }
                } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Button("Import…") { app?.importFootagePicker() }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.content.inputs.project.sources, id: \.id) { source in
                        Label(URL(fileURLWithPath: source.path).lastPathComponent, systemImage: "film")
                    }
                    ForEach(images, id: \.self) { url in
                        Label(url.lastPathComponent, systemImage: "photo")
                    }
                }
                .font(.caption).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .task(id: app?.importing) {
            guard app?.importing != true else { return }
            let inbox = model.directory.appending(path: "assets/inbox")
            images = await Task.detached {
                ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil,
                    options: .skipsHiddenFiles)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            }.value
        }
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
            _ = await model.commit { session throws(PipelineError) in
                try await session.importAudio(file: file, referenceSource: reference, expected: base)
            }
            addingAudio = false
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if !browseFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: browseFolder) }
        if panel.runModal() == .OK, let url = panel.url { browseFolder = url.path }
    }
}
