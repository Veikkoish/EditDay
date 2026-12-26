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

    private struct MediaItem: Hashable {
        let url: URL
        /// As the project stores it.
        let path: String
    }

    private var mediaItems: [MediaItem] {
        // Source paths are stored relative to the project folder (e.g. "media/IMG_4580.MOV").
        let sources = model.content.inputs.project.sources.map { source in
            MediaItem(url: source.path.hasPrefix("/") ? URL(fileURLWithPath: source.path)
                : model.directory.appending(path: source.path).standardizedFileURL, path: source.path)
        }
        return sources + images.map { MediaItem(url: $0, path: "assets/inbox/" + $0.lastPathComponent) }
    }

    @ViewBuilder private func menu(_ item: MediaItem) -> some View {
        if ImportFiles.kind(of: item.url) == .movie {
            let timeline = model.timeline
            Button {
                if let request = timeline.extractRequest(media: item.path) { timeline.extractAudio(request) }
            } label: { Label("Extract Audio", systemImage: "waveform") }
                .disabled(timeline.extractingAudio)
            Button("Extract One Sound…") { timeline.extractRequest = timeline.extractRequest(media: item.path) }
                .disabled(timeline.extractingAudio)
        }
    }

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer()
                Button("Import…") { app?.importFootagePicker() }.controlSize(.small)
                Menu {
                    Button("Choose Default Browse Folder…") { chooseFolder() }
                    Divider()
                    Toggle("Use Preview Proxies", isOn: Binding(
                        get: { model.playback.useProxies }, set: { model.setPreviewProxies($0) }))
                    Menu("Create Preview Proxy") {
                        ForEach(model.content.inputs.project.sources.filter { $0.display != nil }, id: \.id) { source in
                            Button(URL(fileURLWithPath: source.path).lastPathComponent) {
                                model.createPreviewProxy(source)
                            }
                        }
                    }
                    .disabled(model.previewProxyBusy || !model.content.inputs.project.sources.contains { $0.display != nil })
                } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Media settings").accessibilityIdentifier("media-settings")
            }
            if model.previewProxyBusy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Creating preview proxy…").font(.caption)
                    Spacer()
                    Button("Cancel") { model.cancelPreviewProxy() }.controlSize(.small)
                }
            } else if model.playback.useProxies {
                Text("Preview proxies enabled. Exports use originals.")
                    .font(.caption).foregroundStyle(.secondary)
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68, maximum: 112), spacing: 8)], spacing: 8) {
                    ForEach(mediaItems, id: \.self) { item in
                        MediaThumbnail(url: item.url, cacheDirectory: model.paths.cacheDir.appendingPathComponent("posters", isDirectory: true))
                            .contextMenu { menu(item) }
                    }
                }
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
/// Hovering a video scrubs it: the cursor's horizontal position picks the frame, marked by an orange line.
private struct MediaThumbnail: View {
    let url: URL
    let cacheDirectory: URL
    @State private var image: CGImage?
    @State private var hover: Double?
    @State private var scrub: HoverScrubStrip?

    private var isVideo: Bool {
        ImportFiles.kind(of: url) == .movie
    }
    private var shown: CGImage? {
        if let hover, let frame = scrub?.frame(at: hover) { return frame }
        return image
    }
    /// The tile follows the media's own shape, so portrait footage stays portrait.
    private var aspect: CGFloat {
        guard let image, image.width > 0, image.height > 0 else { return 16.0 / 9.0 }
        return CGFloat(image.width) / CGFloat(image.height)
    }

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.quaternary)
                    if let shown {
                        Image(decorative: shown, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height).clipped()
                    } else {
                        Image(systemName: ImportFiles.kind(of: url) == .audio ? "waveform" : "film").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if isVideo, let hover {
                        Rectangle().fill(.orange).frame(width: 1.5)
                            .offset(x: min(geo.size.width - 1.5, max(0, geo.size.width * hover - 0.75)))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        hover = geo.size.width > 0 ? Double(point.x / geo.size.width) : 0
                    case .ended:
                        hover = nil
                    }
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            Text(url.lastPathComponent).font(.caption2).lineLimit(1).truncationMode(.middle)
        }
        .draggable(url)
        .help(url.lastPathComponent)
        .task(id: url) { image = await MediaPoster.image(url, cacheDirectory: cacheDirectory) }
        .task(id: isVideo && hover != nil) {
            // Frames live in a shared in-memory cache; the tile drops its references when the cursor leaves.
            guard isVideo, hover != nil else { scrub = nil; return }
            for await strip in await MediaPoster.loadScrubFrames(url) { scrub = strip }
        }
    }
}
