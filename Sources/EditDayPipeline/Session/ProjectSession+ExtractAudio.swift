import EditDayCore
import EditDayMedia
import Foundation

/// Where extracted sound comes from.
public enum AudioExtractionSource: Sendable, Equatable {
    /// A clip on the timeline (V1 picture or video overlay). Taking all of its sound silences the clip; a part is copied.
    case clip(PrecisionTarget)
    /// A project-relative media file, whether or not it is on the timeline.
    case media(String)
}

public struct AudioExtractionOptions: Sendable, Equatable {
    /// Part to take, in the media file's own seconds. Nil = the clip's visible part, or the whole file.
    public var range: ClosedRange<Double>?
    /// Output time where the taken part starts. Nil = where the clip is, or 0 for a file.
    public var at: Double?
    /// Remove rumble and steady room noise.
    public var clean = false
    /// Raise (or lower) the peak to a healthy level.
    public var normalize = false
    public init(range: ClosedRange<Double>? = nil, at: Double? = nil, clean: Bool = false, normalize: Bool = false) {
        self.range = range; self.at = at; self.clean = clean; self.normalize = normalize
    }
}

/// A distinct sound in a recording, in the media file's own seconds.
public struct DetectedSound: Codable, Sendable, Equatable, Identifiable {
    public var start: Double
    public var end: Double
    public var peakDB: Double
    /// Strongest frequency in Hz when the sound is a clear tone (a chime, a beep); nil for knocks, clicks and speech.
    public var toneHz: Double?
    public var id: Double { start }
    public init(start: Double, end: Double, peakDB: Double, toneHz: Double? = nil) {
        self.start = start; self.end = end; self.peakDB = peakDB; self.toneHz = toneHz
    }
}

extension ProjectSession {
    /// Puts a clip's or file's sound on its own audio track (first free row), as one undo step. Command `extract-audio`.
    ///
    /// A clip is silenced afterwards, so nothing is heard twice. Where the camera of a V1 clip is not heard, because a separate
    /// recording plays, the new track starts muted and the recording is left alone; only a picked range copies that recording.
    /// An existing independent track is replaced in place, keeping its id.
    @discardableResult
    public func extractAudio(from source: AudioExtractionSource, options: AudioExtractionOptions = .init(),
                             expected: EditBase) async throws(PipelineError) -> (snapshot: ProjectSnapshot, trackID: UUID) {
        let store = ProjectStore(directory: directory)
        let diskBase = try await io.run { () throws(PipelineError) -> EditBase in
            try wrapStore { () throws(StoreError) in EditBase(try store.loadSnapshot()) }
        }
        guard diskBase == expected, EditBase(snapshot) == expected else { throw Self.staleEdit }
        if let range = options.range {
            guard range.lowerBound.isFinite, range.upperBound.isFinite, range.lowerBound >= 0, range.upperBound > range.lowerBound else {
                throw .user("Choose a part of the sound that starts at 0 or later and is not empty.")
            }
        }
        if let at = options.at {
            guard at.isFinite, at >= 0 else { throw .user("The sound cannot start before the timeline does.") }
            guard at < max(content.duration, 1) else { throw .user("The sound would start after the end of the timeline (\(Format.number(content.duration, 2)) s).") }
        }

        let project = snapshot.project
        let asset = "assets/audio/\(UUID().uuidString).wav"
        let plan = switch source {
        case .clip(.graphic(let id)): try await overlayPlan(id, options: options, asset: asset, project: project)
        case .clip(.picture(let id)): try await picturePlan(id, options: options, asset: asset, project: project)
        case .clip(.audio(let id)): try await trackPlan(id, options: options, asset: asset, project: project)
        case .clip(.caption): throw .user("A caption has no sound.")
        case .media(let path): try await filePlan(path, options: options, asset: asset, project: project)
        }
        guard plan.duration > 0.001, !plan.parts.isEmpty else { throw .user("There is no sound in that part.") }
        guard plan.duration <= 3_600 else { throw .user("Extract at most an hour of sound at a time.") }
        let destination = directory.appendingPathComponent(asset)
        do {
            try await SoundExtractor.extract(plan.parts, duration: plan.duration,
                                             options: .init(clean: options.clean, normalize: options.normalize, peakRange: plan.peakRange),
                                             to: destination)
        } catch { throw Self.soundError(error) }
        let next = plan.project, summary = "extracted \(plan.track.name)"
        do {
            // The strict base guarantees that `project` is still the one the plan was made from.
            let saved = try await edit(command: "extract-audio", expected: expected) { project, _ in
                project = next
                return summary
            }
            return (saved, plan.track.id)
        } catch {
            if error == Self.staleEdit {
                // A strict conflict guarantees no save occurred. Other errors may follow a save.
                _ = try? await io.run { () throws(PipelineError) in
                    do { try FileManager.default.removeItem(at: destination) } catch { throw .user(error.localizedDescription) }
                }
            }
            throw error
        }
    }

    /// Distinct sounds in the source, in order. Reads only. For a clip: those heard in its visible part. Times are the
    /// same media seconds `AudioExtractionOptions.range` takes.
    public func findSounds(in source: AudioExtractionSource) async throws(PipelineError) -> [DetectedSound] {
        let project = snapshot.project
        let file: URL
        var window = 0...Double.greatestFiniteMagnitude, shift = 0.0
        switch source {
        case .media(let path): file = try mediaFile(path)
        case .clip(.caption): throw .user("A caption has no sound.")
        case .clip(.graphic(let id)):
            let item = try overlay(id, in: project)
            file = try mediaFile(item.asset)
            window = Self.visible(item, pictureEnd: await SoundExtractor.pictureEnd(of: file)).whole
        case .clip(.audio(let id)):
            guard let track = project.audioMix?.tracks.first(where: { $0.id == id }) else { throw .user("Track no longer available.") }
            file = try mediaFile(track.asset)
            window = Self.usable(track, end: .greatestFiniteMagnitude)
        case .clip(.picture(let id)):
            let clip = try picture(id, in: project)
            window = clip.cut.in...clip.cut.out
            if let track = try await linkedSound(of: clip, project: project).first?.track {
                file = try mediaFile(track.asset)
                shift = track.offset
            } else { file = try mediaFile(clip.source.path) }
        }
        do {
            return try await SoundFinder.find(in: file)
                .map { DetectedSound(start: $0.start + shift, end: $0.end + shift, peakDB: $0.peakDB, toneHz: $0.toneHz) }
                .filter { $0.end > window.lowerBound && $0.start < window.upperBound }
        } catch { throw Self.soundError(error) }
    }
}
