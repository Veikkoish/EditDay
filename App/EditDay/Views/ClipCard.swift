import AVFoundation
import EditDayCore
import SwiftUI

/// A clip as a card to choose it by: a frame from its middle, its name and one more line.
struct ClipCard: View {
    let model: ProjectModel
    /// Nil = no picture yet.
    let cutaway: Cutaway?
    var file: URL?
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                ClipThumbnail(file: file ?? cutaway.flatMap { model.content.inputs.cutawayAssets[$0.id] })
                    .frame(height: 80).frame(maxWidth: .infinity)
                    .background(Color(white: 0.1)).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(title).font(.callout).lineLimit(1).truncationMode(.tail)
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(8)
            .background(Surface.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Surface.accent : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A frame from the middle of a video: animated graphics start empty.
struct ClipThumbnail: View {
    let file: URL?
    @State private var image: CGImage?
    private static var frames: [URL: CGImage] = [:]

    var body: some View {
        ZStack {
            Color.clear
            if let image = image ?? file.flatMap({ Self.frames[$0] }) {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.white.opacity(0.4))
            }
        }
        .task(id: file) {
            image = nil
            guard let file else { return }
            image = await Self.load(file)
        }
    }

    static func load(_ file: URL) async -> CGImage? {
        if let ready = frames[file] { return ready }
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let asset = AVURLAsset(url: file), generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        guard let length = try? await asset.load(.duration), length.seconds.isFinite,
              let image = try? await generator.image(at: CMTime(seconds: length.seconds / 2, preferredTimescale: 600)).image else { return nil }
        if frames.count > 200 { frames.removeAll() }
        frames[file] = image
        return image
    }

    /// For snapshots, which do not run `.task`.
    static func preload(_ model: ProjectModel) async {
        for file in model.content.inputs.cutawayAssets.values { _ = await load(file) }
    }
}
