import AVFoundation
import EditDayInboxKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

typealias PickedItem = PhotosPickerItem

extension PhotosPickerItem {
    func load() async throws -> PickedMedia {
        guard let media = try await loadTransferable(type: PickedMedia.self) else { throw InboxError.file("A file could not be read from Photos.") }
        return media
    }
}

/// The original from the library, not a converted copy.
struct PickedMedia: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }

    /// The file is gone when this returns, so it is copied first.
    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedMedia {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(received.file.lastPathComponent)
        do { try FileManager.default.copyItem(at: received.file, to: file) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw InboxError.file("There is no room on this phone for \(received.file.lastPathComponent).")
        }
        return PickedMedia(file: file)
    }
}

enum PhoneThumbnail {
    /// Small, and kept after the file itself is sent and gone.
    static func make(for job: InboxJob, in queue: InboxQueue) async {
        let file = queue.file(job)
        let image: CGImage?
        switch job.kind {
        case .photo:
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            image = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
        case .video:
            // The copy is called "media", so its kind is said here.
            let type = UTType(filenameExtension: (job.name as NSString).pathExtension)?.preferredMIMEType ?? "video/quicktime"
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file, options: [AVURLAssetOverrideMIMETypeKey: type]))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 160, height: 160)
            image = try? await generator.image(at: .zero).image
        case .audio: image = nil
        }
        guard let image, let out = CGImageDestinationCreateWithURL(queue.thumbnail(job) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        CGImageDestinationFinalize(out)
    }
}
