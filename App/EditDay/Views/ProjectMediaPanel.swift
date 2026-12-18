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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 160), spacing: 8)], spacing: 8) {
                    ForEach(mediaItems, id: \.self) { MediaThumbnail(url: $0) }
                }
            }
            Text("Drag a clip onto the timeline to add it as a cutaway.")
                .font(.caption2).foregroundStyle(.tertiary)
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
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        // Any nearby frame will do; exact-time seeks fail on some codecs and short clips.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let wanted = duration.isFinite && duration > 0 ? min(1, duration / 2) : 0
        for seconds in [wanted, 0] {
            if let frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image {
                return frame
            }
        }
        return nil
    }
}
