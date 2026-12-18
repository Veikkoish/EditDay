import AppKit
import AVFoundation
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
        VSplitView {
            VStack(alignment: .leading, spacing: 6) {
                MusicBrowser(model: model)
                    .frame(maxHeight: .infinity)
                HStack(spacing: 6) {
                    Button("Add Audio…") { chooseAudio(align: false) }
                    Button("Align Mic…") { chooseAudio(align: true) }
                        .disabled(model.content.map.entries.isEmpty)
                    Button("Mixer…") { showMixer = true }
                        .popover(isPresented: $showMixer) { AudioMixer(model: model) }
                    if addingAudio { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
            }
            .padding(8)
            .frame(minHeight: 150, idealHeight: 300, maxHeight: .infinity)
            mediaSection
                .frame(minHeight: 120, idealHeight: 260, maxHeight: .infinity)
        }
        .task(id: app?.importing) {
            guard app?.importing != true else { return }
            let inbox = model.directory.appending(path: "assets/inbox")
            images = await Task.detached {
                ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil,
                    options: .skipsHiddenFiles)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            }.value
        }
    }

    private var mediaItems: [URL] {
        let sources = model.content.inputs.project.sources.map { URL(fileURLWithPath: $0.path) }
        return sources + images
    }

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Media").font(.headline)
                Spacer()
                Button("Import…") { app?.importFootagePicker() }.controlSize(.small)
                Menu {
                    Button("Choose Default Browse Folder…") { chooseFolder() }
                } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 160), spacing: 8)], spacing: 8) {
                    ForEach(mediaItems, id: \.self) { MediaThumbnail(url: $0) }
                }
            }
            Text("Drag a clip onto the timeline to add it as a cutaway.")
                .font(.caption2).foregroundStyle(.tertiary)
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

/// A draggable media tile with a poster frame (image thumbnail or the first second of a video).
private struct MediaThumbnail: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            Text(url.lastPathComponent).font(.caption2).lineLimit(1).truncationMode(.middle)
        }
        .draggable(url)
        .help(url.lastPathComponent)
        .task(id: url) { image = await Self.poster(url) }
    }

    private static func poster(_ url: URL) async -> CGImage? {
        if let still = await Thumbnails.image(url, maxSize: 240) { return still }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        return try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
    }
}
