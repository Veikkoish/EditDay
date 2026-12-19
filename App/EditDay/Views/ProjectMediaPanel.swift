import AppKit
import SwiftUI
import EditDayPipeline
import UniformTypeIdentifiers

struct ProjectMediaPanel: View {
    let model: ProjectModel
    @Environment(AppModel.self) private var app: AppModel?
    @AppStorage("mediaBrowseFolder") private var browseFolder = ""
    @State private var images: [URL] = []

    var body: some View {
        mediaSection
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
        // Source paths are stored relative to the project folder (e.g. "media/IMG_4580.MOV").
        let sources = model.content.inputs.project.sources.map { source in
            source.path.hasPrefix("/") ? URL(fileURLWithPath: source.path)
                : model.directory.appending(path: source.path).standardizedFileURL
        }
        return sources + images
    }

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer()
                Button("Import…") { app?.importFootagePicker() }.controlSize(.small)
                Menu {
                    Button("Choose Default Browse Folder…") { chooseFolder() }
                } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            ScrollView {
                if mediaItems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        EmptyHint(text: "No media yet.")
                        Button("Import Footage…") { app?.importFootagePicker() }
                            .disabled(app?.importing == true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 160), spacing: 8)], spacing: 8) {
                    ForEach(mediaItems, id: \.self) { MediaThumbnail(url: $0, cacheDirectory: model.paths.cacheDir.appendingPathComponent("posters", isDirectory: true)) }
                }
            }
            if !mediaItems.isEmpty {
                Text("Drag a clip onto the timeline to add it as a cutaway.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(8)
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
    let cacheDirectory: URL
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
        .task(id: url) { image = await MediaPoster.image(url, cacheDirectory: cacheDirectory) }
    }
}
