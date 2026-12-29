import CoreGraphics
import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation
import Synchronization

/// The last export: `derived/render.json` for final renders, `derived/render.preview.json` for previews.
public struct RenderRecord: Codable, Sendable, Equatable {
    public var report: ExportReport
    /// "final" or "preview".
    public var preset: String
    public var preview: Bool
    public var timelineDuration: Double
    public var captionCount: Int
    public var projectVersion: Int
    public var platform: String? = nil
    public var trackSignature: String? = nil
    public var fileIdentity: String? = nil
    /// What the video was made from, so that a new version that changes nothing in it needs no new export.
    public var contentKey: String? = nil

    /// Whether the video still shows the project as it is now.
    func matches(_ project: Project, projectDir: URL) -> Bool {
        projectVersion == project.version || contentKey != nil && contentKey == Self.contentKey(project, projectDir: projectDir)
    }

    /// Everything of the project that can show in the video: the words are kept beside it, and dismissed suggestions are not in it.
    static func contentKey(_ project: Project, projectDir: URL) -> String? {
        var project = project
        project.version = 0
        project.dismissedSuggestions = nil
        project.cover = nil  // a picture beside the video
        guard var data = try? ProjectCoding.encode(project) else { return nil }
        for file in [TranscriptFiles.wordsFile, TranscriptFiles.captionsFile] {
            data.append(Data(file.utf8))
            if let more = try? Data(contentsOf: projectDir.appendingPathComponent(file)) { data.append(more) }
        }
        return ProjectSnapshot.digest(of: data)
    }
}

public struct RenderSummary: Codable, Sendable, Equatable {
    public var file: String
    public var seconds: Double
    public var bytes: Int
    public var codec: String
    public var width: Int
    public var height: Int
    public var preview: Bool
    public var captions: Int
    public var lufsIn: Double?
    public var lufsOut: Double?
    public var truePeakOut: Double?
    public var gainDB: Double
    /// Mastering target (LUFS).
    public var targetLUFS: Double?
    public var elapsed: Double
    /// Rendered seconds per wall-clock second.
    public var speed: Double
    /// Cutaways drawn (skipped ones are listed in `notes`).
    public var cutaways: Int? = nil
    /// Skipped cutaways and similar render notes, one line each.
    public var notes: [String]? = nil
    public var trackSignature: String? = nil
    /// The `.srt` file written beside the video.
    public var subtitles: String? = nil
    /// The cover written beside the video, if one was chosen.
    public var cover: String? = nil

    public var humanLines: [String] {
        func f(_ v: Double?) -> String { v.map { Format.number($0, 1) } ?? "-" }
        let mb = Format.number(Double(bytes) / 1_048_576, 1)
        var lines = [
            "rendered \(file)",
            "\(Format.number(seconds, 1)) s, \(mb) MB, \(codec) \(width)×\(height), \(captions) captions",
            "LUFS \(f(lufsIn)) → \(f(lufsOut)), TP \(f(truePeakOut)) dBTP, gain \(Format.number(gainDB, 1)) dB",
        ]
        if let cutaways, cutaways > 0 { lines.append("\(cutaways) cutaway\(cutaways == 1 ? "" : "s")") }
        if let note = levelNote { lines.append("note: \(note)") }
        if let subtitles { lines.append("subtitles \(subtitles)") }
        if let cover { lines.append("cover \(cover)") }
        let all = notes ?? []
        lines += all.prefix(5).map { "note: \($0)" }
        if all.count > 5 { lines.append("note: … \(all.count - 5) more (--json lists all \(all.count))") }
        lines.append("elapsed \(Format.number(elapsed, 1)) s (\(Format.number(speed, 1))× realtime)")
        return lines
    }

    /// The exporter never turns audio down: with the input already above target it keeps the level and only
    /// limits peaks, which can measure slightly quieter than the input.
    public var levelNote: String? {
        guard abs(gainDB) < 0.05, let lufsIn, let targetLUFS, lufsIn > targetLUFS else { return nil }
        return "input already above target; kept level (limited peaks)"
    }
}

public struct RenderProject: Sendable {
    public var paths: EditDayPaths
    /// Renders the motion pieces before a final render (injected by tests).
    public var motion: MotionPipeline
    /// Stage lines of a final render (matte generation, background render); stderr by default.
    public var status: (@Sendable (String) -> Void)? = { line in
        FileHandle.standardError.write(Data("\(line)\n".utf8))
    }
    public static let recordFile = "derived/render.json"
    public static let previewRecordFile = "derived/render.preview.json"

    public init(paths: EditDayPaths, motion: MotionPipeline = MotionPipeline()) {
        self.paths = paths
        self.motion = motion
    }

    public static func outputURL(project: Project, preview: Bool, projectDir: URL) -> URL {
        projectDir.appendingPathComponent("renders/\(project.id)-v\(project.version)\(preview ? "-preview" : "").mp4")
    }

    /// `progress` receives 0…1 from the exporter (called on an arbitrary thread). `preparing` receives what is being
    /// made before that (graphics, cutouts) and how far along it is. Without `captions` the file gets its own name and is not
    /// recorded as the project's render, so publishing never picks it up.
    /// So does a file of another `size` than the project's. `subtitles` also writes the captions beside the video as `.srt`.
    public func run(preview: Bool = false, out: URL? = nil, projectDir: URL, platform: String? = nil, captions: Bool = true, subtitles: Bool = false, size exportSize: ExportSize = .standard,
                    progress: (@Sendable (Double) -> Void)? = nil,
                    preparing: (@Sendable (String, Double) -> Void)? = nil) async throws(PipelineError) -> RenderSummary {
        if let platform, !ProjectAudio.publishingPlatforms.contains(platform) {
            throw .user("Unknown audio platform " + platform)
        }
        if preview, exportSize != .standard { throw .user("A preview has one size.") }
        // A final render can overwrite the file an upload is reading.
        let publishLock: PublishLock?
        do { publishLock = preview ? nil : try await PublishLock.acquireWaiting(projectDir: projectDir) }
        catch { throw .publish(error) }
        defer { withExtendedLifetime(publishLock) {} }
        // Motion pieces are rendered before the composition is built; previews and stills use the files as they are.
        // A piece that fails is a note and is left out (never drawn from a stale file); cancellation still aborts.
        let ensured = preview ? MotionEnsureOutcome(notes: [], failed: []) : try await motion.ensure(
            projectDir: projectDir, progress: preparing.map { p in { @Sendable _, done in p("Rendering graphics", done) } })
        var motionNotes = ensured.notes
        // Layout C: background (may render a motion piece and record it), then the person mattes. Any other layout
        // gets nil here and renders exactly as before.
        // A preview render (also `eday sheet`'s fallback) only uses what exists, like motion pieces: no matte
        // generation, no background render, no history version.
        let stored = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).load() }
        let resolved = preview ? BackgroundResolver.existing(stored, projectDir: projectDir)
            : try await BackgroundResolver.resolveWithNotes(stored, projectDir: projectDir, motion: motion,
                                                           progress: status.map(StageLines.throttled))
        motionNotes += resolved.notes
        let inputs = try RenderInputs.load(projectDir: projectDir, excluding: Set(ensured.failed))
        var cutout: CutoutInput?
        if resolved.background != nil || !inputs.timeline.sectionMatteSources.isEmpty {
            let mattes: (mattes: [String: URL], notes: [String])
            if preview {
                let found = MatteCache.existing(inputs, projectDir: projectDir)
                mattes = (found, found.isEmpty ? ["cutout: no matte yet (a final eday render makes it)"] : [])
            } else {
                mattes = try await MatteCache.ensure(
                    inputs, projectDir: projectDir, progress: status.map(StageLines.throttled),
                    fraction: preparing.map { p in { @Sendable done in p("Cutting out person", done) } })
            }
            if !preview { try inputs.timeline.requireMattes(mattes.mattes, notes: mattes.notes) }
            motionNotes += mattes.notes
            cutout = MatteCache.cutoutInput(background: resolved.background, mattes: mattes.mattes)
        }
        if !preview {
            motionNotes += try await StabilizationCache.ensure(inputs, progress: preparing.map { p in { @Sendable done in p("Stabilizing", done) } })
        } else if StabilizationCache.isMissing(inputs) {
            motionNotes.append("stabilization: not measured yet (eday stabilize or a final eday render does it)")
        }
        let steady = StabilizationCache.existing(inputs)
        // After steadying: the face is followed as it is drawn.
        if !preview {
            motionNotes += try await FaceCache.ensure(inputs, progress: preparing.map { p in { @Sendable done in p("Finding faces", done) } })
        } else if FaceCache.isMissing(inputs) {
            motionNotes.append("face framing: not measured yet (eday reframe or a final eday render does it)")
        }
        let faces = FaceCache.existing(inputs)
        let project = inputs.project, contentKey = RenderRecord.contentKey(inputs.project, projectDir: projectDir)
        let style = (caption: inputs.style, audio: inputs.audio)
        var timeline = inputs.timeline
        let subtitleText = subtitles ? Subtitles.srt(timeline.shownCaptions) : nil
        if !captions { (timeline.captions, timeline.translated) = ([], nil) }
        let mix = project.audioMix?.forPlatform(platform)
        // A voice-over that is left out for this platform is no reason to turn the music down.
        if let mix, mix != project.audioMix { timeline.speech = inputs.speech(in: mix) }
        motionNotes += LUTFiles.problems(project, projectDir: projectDir)
        try await VoiceCache.ensure(inputs, mix: mix, progress: preparing.map { p in { @Sendable done in p("Enhancing the voice", done) } })
        let voice = VoiceCache.existing(inputs, mix: mix)
        if let note = inputs.duckNote { motionNotes.append(note) }
        guard !timeline.segments.isEmpty else { throw .user("nothing to render: the project has no sources") }
        guard let pixels = exportSize.pixels(project.format) else { throw .user("The video is \(Format.size(project.format.width, project.format.height)) already.") }
        var graphics = inputs.cutawayAssets, background = resolved.background
        if exportSize != .standard {
            let sharp = try await motion.sharp(exportSize.factor, inputs: inputs, projectDir: projectDir,
                                               progress: preparing.map { p in { @Sendable done in p("Rendering graphics in 4K", done) } })
            graphics.merge(sharp.files) { $1 }
            motionNotes += sharp.notes
            if let drawn = background {
                let sharp = try await motion.sharpBackground(drawn, exportSize.factor, project: project, projectDir: projectDir)
                background = sharp.background
                motionNotes += sharp.note.map { [$0] } ?? []
                cutout = cutout.flatMap { MatteCache.cutoutInput(background: sharp.background, mattes: $0.mattes) }
            }
            motionNotes.append("4K: " + timeline.footageDetail(project.sources).sentence)
        }
        let sources = inputs.sources

        var base = Self.outputURL(project: project, preview: preview, projectDir: projectDir)
        for (left, name) in [(exportSize == .standard, exportSize.rawValue), (captions, "no-captions")] where !left {
            base = base.deletingLastPathComponent().appendingPathComponent(base.deletingPathExtension().lastPathComponent + "-\(name).mp4")
        }
        let target = out ?? platform.map {
            base.deletingLastPathComponent().appendingPathComponent(base.deletingPathExtension().lastPathComponent + "-" + $0 + ".mp4")
        } ?? base
        let renderID = UUID()
        let layers = RenderLayers.register(inputs: inputs, renderID: renderID, background: background)
        defer { layers.unregister() }  // also keeps the registration alive until the export is done

        let size = preview ? PreviewBuilder.renderSize(timeline) : CGSize(width: pixels.width, height: pixels.height)
        let report: ExportReport
        let notes: [String]
        let drawn: Int
        do {
            let built = try await CompositionBuilder.build(
                timeline: timeline, sources: sources, cutawayAssets: graphics,
                renderSize: size, renderID: renderID, cutout: cutout, steady: steady, faces: faces,
                audio: mix, projectDir: projectDir, voice: voice)
            notes = built.cutawayNotes
            drawn = built.drawnCutaways
            report = try await Exporter.export(
                built: built, timeline: timeline, to: target, preset: preview ? .preview : .final(size: size, fps: timeline.fps), audio: style.audio,
                progress: progress)
        } catch { throw .render(error) }

        guard let fileIdentity = ContentHashCache.fileIdentity(report.file) else { throw .user("Cannot verify the completed export. Render again.") }
        let record = RenderRecord(
            report: report, preset: preview ? "preview" : "final", preview: preview, timelineDuration: timeline.duration, captionCount: timeline.shownCaptions.count,
            projectVersion: project.version, platform: platform, trackSignature: inputs.trackSignature, fileIdentity: fileIdentity,
            contentKey: contentKey)
        if captions, exportSize == .standard { try TranscriptFiles.write(record, to: projectDir.appendingPathComponent(preview ? Self.previewRecordFile : Self.recordFile)) }

        if !preview {
            LeftoverFiles.sweep(projectDir: projectDir)
            do throws(PipelineError) {
                let swept = try MotionGC.autoGC(projectDir: projectDir)
                if !swept.removed.isEmpty { motionNotes += ["motion cache over 1 GB: " + (swept.humanLines.first ?? "")] }
            } catch { motionNotes.append("motion cache not cleaned: \(error.message)") }
        }

        var subtitleFile: URL?
        if let subtitleText {
            let beside = SubtitleExport.file(beside: target, language: inputs.captionLanguage)
            // The video is done by now: subtitles that cannot be written are no reason to call the export failed.
            do throws(PipelineError) {
                if out == nil { try SubtitleExport.write(subtitleText, to: beside); subtitleFile = beside } else {
                    subtitleFile = try SubtitleExport.writeBeside(subtitleText, at: beside)
                }
            } catch { motionNotes.append("no subtitles: \(error.message)") }
        }
        var coverFile: URL?
        if !preview, let place = inputs.cover {
            var shown = inputs
            if !captions { (shown.detailed.timeline.captions, shown.detailed.timeline.translated) = ([], nil) }
            do throws(PipelineError) {
                let parts = CoverPicture.Parts(graphics: graphics, background: background, cutout: cutout, steady: steady, faces: faces)
                let image = try await CoverPicture.image(shown, at: place.time, parts: parts, size: size)
                coverFile = try CoverPicture.write(image, to: CoverPicture.file(beside: target), keeping: out != nil)
                if place.isMoved { motionNotes.append(VideoCover.movedNote) }
            } catch { motionNotes.append("no cover: \(error.message)") }
        }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: target.path))?[.size] as? Int) ?? 0
        return RenderSummary(
            file: Self.display(target, projectDir: projectDir), seconds: report.duration, bytes: bytes,
            codec: preview ? "h264" : "hevc", width: Int(size.width), height: Int(size.height), preview: preview,
            captions: timeline.shownCaptions.count, lufsIn: report.loudnessIn?.integratedLUFS,
            lufsOut: report.loudnessOut?.integratedLUFS, truePeakOut: report.loudnessOut?.truePeakDBTP,
            gainDB: report.gainDB, targetLUFS: style.audio.integratedLUFS, elapsed: report.elapsed, speed: report.elapsed > 0 ? report.duration / report.elapsed : 0,
            cutaways: drawn, notes: Self.summaryNotes(inputs: inputs, render: motionNotes + notes), trackSignature: inputs.trackSignature,
            subtitles: subtitleFile.map { Self.display($0, projectDir: projectDir) }, cover: coverFile.map { Self.display($0, projectDir: projectDir) })
    }

    /// Cutaways dropped before rendering, then those the composition skipped.
    static func summaryNotes(inputs: RenderInputs, render: [String]) -> [String] {
        inputs.detailed.droppedCutaways.map(\.note) + render
    }

    static func display(_ url: URL, projectDir: URL) -> String {
        let base = projectDir.standardizedFileURL.path + "/"
        let p = url.standardizedFileURL.path
        return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : p
    }
}

/// Stage lines that end in a percentage are passed on only when the percentage crosses a 10 % step (renderers
/// report every frame); other lines pass unchanged.
enum StageLines {
    static func throttled(_ sink: @escaping @Sendable (String) -> Void) -> @Sendable (String) -> Void {
        let last = Mutex<[String: Int]>([:])
        return { line in
            guard line.hasSuffix("%"), let cut = line.dropLast().lastIndex(where: { !$0.isNumber }),
                  let value = Int(line[line.index(after: cut)..<line.index(before: line.endIndex)]) else {
                sink(line)
                return
            }
            let key = String(line[...cut]), step = value / 10
            let fresh = last.withLock { seen in
                defer { seen[key] = max(seen[key] ?? -1, step) }
                return step > (seen[key] ?? -1)
            }
            if fresh { sink(line) }
        }
    }
}
