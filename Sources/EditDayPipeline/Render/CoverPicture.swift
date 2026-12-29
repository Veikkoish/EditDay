import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import ImageIO

/// The cover of a video as a picture. It is drawn like every other frame, from the same composition, so it is that frame.
public enum CoverPicture {
    /// Everything besides the edit itself that goes into a frame; an export has its own, larger graphics.
    struct Parts {
        var graphics: [String: URL]
        var background: ResolvedBackground?
        var cutout: CutoutInput?
        var steady: SteadySet
        var faces: [String: FacePath]

        /// What is there now, as preview and stills use it.
        static func existing(_ inputs: RenderInputs) async -> Parts {
            let cutout = CutoutPreview(inputs)
            return Parts(graphics: inputs.cutawayAssets, background: cutout.background, cutout: cutout.input,
                         steady: await SteadySet.load(inputs), faces: await FaceCache.load(inputs))
        }
    }

    /// The cover of the edit as it is now, at the size of the preview unless told otherwise. Nil when none was chosen.
    public static func image(content: SessionContent, size: CGSize? = nil) async throws(PipelineError) -> CGImage? {
        guard let place = content.cover else { return nil }
        return try await image(content.inputs, at: place.time, parts: await .existing(content.inputs),
                               size: size ?? PreviewBuilder.renderSize(content.timeline))
    }

    static func image(_ inputs: RenderInputs, at time: Double, parts: Parts, size: CGSize) async throws(PipelineError) -> CGImage {
        let timeline = inputs.timeline
        guard !timeline.segments.isEmpty else { throw .user("nothing to show: the timeline is empty") }
        let layers = RenderLayers.register(inputs: inputs, renderID: UUID(), background: parts.background)
        defer { layers.unregister() }  // also keeps the registration alive until the frame is drawn
        let built: BuiltComposition
        do {
            built = try await CompositionBuilder.build(timeline: timeline, sources: inputs.sources, cutawayAssets: parts.graphics,
                                                       renderSize: size, renderID: layers.renderID, cutout: parts.cutout,
                                                       steady: parts.steady, faces: parts.faces, audio: nil, projectDir: inputs.projectDir)
        } catch { throw .render(error) }
        guard let image = try await StillFrame.images(of: built, atOutput: [time], timeline: timeline, size: size).first else {
            throw .user("nothing to show")
        }
        return image
    }

    /// Where the cover of `video` goes.
    static func file(beside video: URL) -> URL {
        video.deletingLastPathComponent().appendingPathComponent(video.deletingPathExtension().lastPathComponent + "-cover.jpg")
    }

    /// As JPEG or PNG, by the ending of `file`. With `keeping`, another picture there stays and this one gets the next free
    /// name: beside a video the user named, it may be theirs. Returns where it went.
    @discardableResult
    static func write(_ image: CGImage, to file: URL, keeping: Bool = false) throws(PipelineError) -> URL {
        let type: String
        switch file.pathExtension.lowercased() {
        case "jpg", "jpeg": type = "public.jpeg"
        case "png": type = "public.png"
        default: throw .user("A picture is saved as .jpg or .png.")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { throw .user("Cannot make the picture.") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw .user("Cannot make the picture.") }
        let base = file.deletingPathExtension().lastPathComponent
        var file = file, number = 1
        while keeping, FileManager.default.fileExists(atPath: file.path), (try? Data(contentsOf: file)) != data as Data {
            number += 1
            file = file.deletingLastPathComponent().appendingPathComponent("\(base)-\(number).\(file.pathExtension)")
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (data as Data).write(to: file, options: .atomic)
        } catch { throw .user("Cannot write \(file.path): \(error.localizedDescription)") }
        return file
    }
}

extension SessionContent {
    /// Where the chosen cover is now; nil when none was chosen or there is nothing on the timeline.
    public var cover: VideoCover.Place? { inputs.cover }
    /// Whether `other` is the same video with another cover.
    public func differsOnlyInCover(from other: SessionContent) -> Bool {
        var same = self
        same.inputs.project.cover = other.inputs.project.cover
        same.inputs.project.version = other.inputs.project.version
        return self != other && same == other
    }
}

extension RenderInputs {
    var cover: VideoCover.Place? {
        guard !timeline.segments.isEmpty else { return nil }
        return project.cover?.place(in: detailed.map, duration: timeline.duration, fps: max(timeline.fps, 1))
    }
}

public struct CoverSummary: Codable, Sendable, Equatable {
    public var file: String
    /// Timeline seconds.
    public var time: Double
    public var width: Int, height: Int
    public var notes: [String]

    public var humanLines: [String] { ["cover \(file)", "\(width)×\(height), the frame at \(Format.timestamp(time))"] + notes.map { "note: \($0)" } }
}

/// Saves the cover without exporting the video.
public struct CoverExport: Sendable {
    public var motion = MotionPipeline()
    public init() {}

    /// `out` nil: `renders/<id>-v<version>-cover.jpg`. Its ending decides between JPEG and PNG.
    public func run(projectDir: URL, out: URL? = nil, size: ExportSize = .standard) async throws(PipelineError) -> CoverSummary {
        let ensured = try await motion.ensure(projectDir: projectDir)
        let inputs = try RenderInputs.load(projectDir: projectDir, excluding: Set(ensured.failed)), format = inputs.project.format
        guard let place = inputs.cover else { throw .user("No cover is chosen. Use eday cover set <seconds>.") }
        guard let pixels = size.pixels(format) else { throw .user("The video is \(Format.size(format.width, format.height)) already.") }
        var parts = await CoverPicture.Parts.existing(inputs), notes = ensured.notes
        if size != .standard {
            let sharp = try await motion.sharp(size.factor, inputs: inputs, projectDir: projectDir, progress: nil)
            parts.graphics.merge(sharp.files) { $1 }
            notes += sharp.notes
            if let drawn = parts.background {
                let sharp = try await motion.sharpBackground(drawn, size.factor, project: inputs.project, projectDir: projectDir)
                parts.background = sharp.background
                parts.cutout = parts.cutout.flatMap { MatteCache.cutoutInput(background: sharp.background, mattes: $0.mattes) }
                notes += sharp.note.map { [$0] } ?? []
            }
        }
        if StabilizationCache.isMissing(inputs) || FaceCache.isMissing(inputs) || !CutoutPreview(inputs).notes.isEmpty {
            notes.append("a cutout, steadying or face framing is not made yet, so it is not on this picture; eday render makes it")
        }
        if place.isMoved { notes.append(VideoCover.movedNote) }
        let image = try await CoverPicture.image(inputs, at: place.time, parts: parts, size: CGSize(width: pixels.width, height: pixels.height))
        let video = RenderProject.outputURL(project: inputs.project, preview: false, projectDir: projectDir)
        let base = video.deletingPathExtension().lastPathComponent + (size == .standard ? "" : "-\(size.rawValue)")
        let named = video.deletingLastPathComponent().appendingPathComponent(base + ".mp4")
        let file = out ?? CoverPicture.file(beside: named)
        try CoverPicture.write(image, to: file)
        return CoverSummary(file: RenderProject.display(file, projectDir: projectDir), time: place.time, width: image.width, height: image.height, notes: notes)
    }
}

extension VideoCover {
    static let movedNote = "The moment chosen for the cover was cut, so the nearest frame that is left is used."
}
