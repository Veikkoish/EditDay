import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation

/// Something worth a look before the video goes out. Nothing here stops an export.
public struct ExportIssue: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case missingFile, unreadableFile, notShown, markStops, redrawn, endsEarly, blackGap
        case fastCaption, coveredCaption, untranslated, noSound, doubledVoice, license, movedCover
    }
    public var kind: Kind
    public var message: String
    /// Where on the timeline (seconds); nil when it is about the whole video.
    public var time: Double?

    /// Good to know, but nothing is wrong.
    public var isNote: Bool { kind == .license || kind == .redrawn || kind == .movedCover }

    public init(kind: Kind, message: String, time: Double?) {
        self.kind = kind; self.message = message; self.time = time
    }
}

public struct ExportCheckReport: Codable, Sendable, Equatable {
    public var issues: [ExportIssue]

    public var humanLines: [String] {
        issues.isEmpty ? ["nothing to fix before export"]
            : issues.map { issue in (issue.time.map { Format.timestamp($0) + " " } ?? "") + issue.message }
    }
}

/// Export checks (PLAN, product direction). Loudness is mastered on export, so it needs no check.
public enum ExportChecks {
    /// Captions follow speech, and quick speech reaches 30 letters a second. Faster than this nobody reads along.
    static let charactersPerSecond = 45.0
    static let shortestCaption = 0.25

    /// Blocking file checks: call off the cooperative pool.
    public static func run(_ content: SessionContent, projectDir: URL, platform: String? = nil) -> ExportCheckReport {
        let (pictureEnds, noPicture) = footage(content), (shown, tooShort) = shortVideos(content)
        var issues = missingFiles(content, projectDir: projectDir, platform: platform) + noPicture + notShown(content) + tooShort
            + graphics(content, projectDir: projectDir) + marks(content)
            + sound(content, platform: platform) + doubledVoice(content, platform: platform)
            + gaps(shown, pictureEnds: pictureEnds) + fastCaptions(content.shownCaptions) + untranslated(content)
            + licenses(content, projectDir: projectDir)
        if let cover = content.cover, cover.isMoved { issues.append(ExportIssue(kind: .movedCover, message: VideoCover.movedNote, time: cover.time)) }
        return ExportCheckReport(issues: issues)
    }

    /// Loads the project and checks it, captions under the platforms' buttons included (the export sheet has its own line for those).
    public static func run(projectDir: URL, platform: String? = nil) throws(PipelineError) -> ExportCheckReport {
        let project = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).load() }
        let content = try SessionContent.load(project: project, projectDir: projectDir)
        var report = run(content, projectDir: projectDir, platform: platform)
        let wanted: Platform.ID? = platform == "youtube" ? .shorts : platform == "instagram" ? .instagram : platform == "tiktok" ? .tiktok : nil
        let bounds = CaptionBounds.normalized(content: content)
        for p in content.inputs.zones.platforms where wanted == nil || p.id == wanted {
            let covered = CaptionSafeZoneNavigation.violations(captions: content.shownCaptions, bounds: bounds, platform: p)
            guard let first = covered.first else { continue }
            report.issues.append(ExportIssue(kind: .coveredCaption, message: "\(counted(covered.count, "caption")) may be covered by \(p.name)'s controls.",
                                             time: first.outputStart))
        }
        return report
    }

    private static func missingFiles(_ content: SessionContent, projectDir: URL, platform: String?) -> [ExportIssue] {
        func exists(_ url: URL?) -> Bool { url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        var out: [ExportIssue] = [], seen = Set<String>()
        for s in content.timeline.segments where seen.insert(s.sourceId).inserted && !exists(content.inputs.sources[s.sourceId]) {
            let name = content.inputs.sources[s.sourceId]?.lastPathComponent ?? s.sourceId
            out.append(ExportIssue(kind: .missingFile, message: "\(name) is missing, so the video cannot be exported.", time: s.outputStart))
        }
        // Motion graphics are drawn again on export.
        for c in content.timeline.cutaways where c.kind != "motion" && !exists(content.inputs.cutawayAssets[c.id]) {
            out.append(ExportIssue(kind: .missingFile, message: "\(title(c.id, content)) is missing and will not show.", time: c.outputStart))
        }
        var opens: [URL: Bool] = [:]
        for c in content.timeline.cutaways where c.kind != "motion" {
            guard let url = content.inputs.cutawayAssets[c.id], exists(url) else { continue }
            let ok = opens[url] ?? (c.kind == "photo" ? MediaCheck.opensAsPhoto(url) : MediaCheck.opensAsVideo(url))
            opens[url] = ok
            if !ok { out.append(ExportIssue(kind: .unreadableFile, message: "\(title(c.id, content)) cannot be opened and will not show.", time: c.outputStart)) }
        }
        for t in content.inputs.project.audioMix?.forPlatform(platform).tracks ?? [] where !t.level.muted {
            let url = projectDir.appendingPathComponent(t.asset)
            if !exists(url) {
                out.append(ExportIssue(kind: .missingFile, message: "The sound \(t.name) is missing, so the video cannot be exported.", time: nil))
            } else if !MediaCheck.opensAsSound(url) {
                out.append(ExportIssue(kind: .unreadableFile, message: "The sound \(t.name) cannot be opened, so the video cannot be exported.", time: nil))
            }
        }
        let project = content.inputs.project
        out += LUTFiles.problems(project, projectDir: projectDir).map { ExportIssue(kind: .missingFile, message: $0, time: nil) }
        if project.layout == .cutout, let background = project.typedBackground, background.knownKind != .motion {
            if let found = BackgroundResolver.existing(project, projectDir: projectDir).background {
                if !(found.kind == .image ? MediaCheck.opensAsPhoto(found.url) : MediaCheck.opensAsVideo(found.url)) {
                    out.append(ExportIssue(kind: .unreadableFile, message: "The background cannot be opened and will be black.", time: nil))
                }
            } else {
                out.append(ExportIssue(kind: .missingFile, message: "The background is missing, so the plain video shows instead.", time: nil))
            }
        }
        return out
    }

    /// Where the picture of each source on the main track ends, and the files that have none at all.
    private static func footage(_ content: SessionContent) -> (ends: [String: Double], issues: [ExportIssue]) {
        var ends: [String: Double] = [:], issues: [ExportIssue] = [], seen = Set<String>()
        for s in content.timeline.segments where seen.insert(s.sourceId).inserted {
            guard let url = content.inputs.sources[s.sourceId], FileManager.default.fileExists(atPath: url.path) else { continue }
            if let end = MediaCheck.pictureEnd(url) {
                ends[s.sourceId] = end
            } else {
                issues.append(ExportIssue(kind: .unreadableFile, message: "\(url.lastPathComponent) has no picture, so the video cannot be exported.",
                                          time: s.outputStart))
            }
        }
        return (ends, issues)
    }

    private static func notShown(_ content: SessionContent) -> [ExportIssue] {
        content.inputs.detailed.droppedCutaways.filter { !undrawn(content).contains($0.id) }.map { dropped in
            let why = switch dropped.reason {
            case .fullyCut: "its words were cut"
            case .tooShort: "it has no time left"
            case .missingAsset: "its file is not in the project"
            case .invalidAnchor: "its words no longer exist"
            case .unsupportedKind, .unsupportedPlacement: "it is of an unknown kind"
            }
            return ExportIssue(kind: .notShown, message: "\(title(dropped.id, content)) will not show: \(why).", time: nil)
        }
    }

    /// Motion graphics are drawn again on export with their current settings and template; the preview may show an older drawing.
    private static func graphics(_ content: SessionContent, projectDir: URL) -> [ExportIssue] {
        let starts = Dictionary(content.timeline.cutaways.map { ($0.id, $0.outputStart) }, uniquingKeysWith: { a, _ in a }), waiting = undrawn(content)
        var issues: [ExportIssue] = [], redrawn: [Cutaway] = []
        for cutaway in content.inputs.project.cutaways where cutaway.kind == .motion && (starts[cutaway.id] != nil || waiting.contains(cutaway.id)) {
            do throws(PipelineError) {
                let piece = try MotionPieces.resolve(cutaway, inputs: content.inputs, projectDir: projectDir,
                                                     templates: MotionRenderers.templatesDirectory, backend: MotionRenderers.defaultBackend)
                if !FileManager.default.fileExists(atPath: projectDir.appendingPathComponent(piece.asset).path) { redrawn.append(cutaway) }
            } catch {
                issues.append(ExportIssue(kind: .notShown, message: "\(title(cutaway.id, content)) will not show: \(error.message)", time: starts[cutaway.id]))
            }
        }
        redrawn.sort { (starts[$0.id] ?? 0) < (starts[$1.id] ?? 0) }
        if let first = redrawn.first {
            let name = title(first.id, content)
            let what = redrawn.count == 1 ? "\(name) is" : "\(redrawn.count) graphics are"
            issues.append(ExportIssue(kind: .redrawn, message: "\(what) out of date in the preview\(redrawn.count == 1 ? "" : ", first \(name)"). "
                + "The export draws \(redrawn.count == 1 ? "it" : "them") again and may look different.", time: starts[first.id]))
        }
        return issues
    }

    /// A followed mark knows its way only as far as it was followed; a clip trimmed longer than that shows without it.
    private static func marks(_ content: SessionContent) -> [ExportIssue] {
        let ids = content.timeline.segments.compactMap { $0.highlights == nil || $0.hidden == true ? nil : "V1:" + ($0.cutID ?? "") }
            + content.timeline.cutaways.compactMap { $0.highlights == nil ? nil : $0.id }
        var issues: [ExportIssue] = []
        for id in ids {
            guard let clip = try? MarkClip.find(id, in: content) else { continue }
            for mark in clip.marks(in: content.inputs.project) {
                guard let keys = mark.path?.keys, let first = keys.first, let last = keys.last else { continue }
                let from = max(clip.shown.lowerBound, mark.start), to = min(clip.shown.upperBound, mark.end ?? .infinity)
                guard to > from, first.time - from > 0.3 || to - last.time > 0.3 else { continue }
                let time = first.time - from > 0.3 ? from : last.time
                issues.append(ExportIssue(kind: .markStops, message: "The mark \(mark.title) covers only part of its clip. Follow it again (eday mask track \(id) \(mark.id)).",
                                          time: clip.output(max(from, time))))
            }
        }
        return issues
    }

    /// Graphics that have no file yet; the export draws them first.
    private static func undrawn(_ content: SessionContent) -> Set<String> {
        let motion = Set(content.inputs.project.cutaways.filter { $0.kind == .motion && $0.asset == nil }.map(\.id))
        return motion.intersection(content.inputs.detailed.droppedCutaways.filter { $0.reason == .missingAsset }.map(\.id))
    }

    /// Videos over words that last longer than the file: they stop, and what is under them comes back. (Videos placed by hand
    /// start over instead.) `shown`: the timeline with their real ends.
    private static func shortVideos(_ content: SessionContent) -> (shown: RenderTimeline, issues: [ExportIssue]) {
        var shown = content.timeline, issues: [ExportIssue] = []
        for (i, c) in shown.cutaways.enumerated() where c.kind == "video" && !c.isManual {
            guard let url = content.inputs.cutawayAssets[c.id], let end = MediaCheck.pictureEnd(url) else { continue }
            let length = c.outputEnd - c.outputStart, left = end - max(c.assetIn, 0) - max(c.mediaOffset, 0)
            guard left < length - 0.1 else { continue }
            shown.cutaways[i].outputEnd = c.outputStart + max(0, left)
            let message = left > 0 ? "\(title(c.id, content)) is \(Format.number(length - left, 1)) s shorter than its words and stops early."
                : "\(title(c.id, content)) will not show: it starts past the end of its file."
            issues.append(ExportIssue(kind: left > 0 ? .endsEarly : .notShown, message: message, time: c.outputStart + max(0, left)))
        }
        return (shown, issues)
    }

    /// Stretches where neither the main track nor a full-screen picture draws anything. A motion graphic counts as a picture:
    /// a title on black is a choice. A hidden clip draws nothing, nor does one that is see-through or moved out of the picture. `pictureEnds`: where a source's picture stops, when its sound goes on.
    static func gaps(_ timeline: RenderTimeline, pictureEnds: [String: Double] = [:]) -> [ExportIssue] {
        guard !timeline.segments.isEmpty, timeline.fps > 0 else { return [] }
        var covered = timeline.segments.filter { !$0.isNeverSeen }.map { s in
            // Cameras often record a little more sound than picture.
            let missing = s.freeze != nil ? 0 : pictureEnds[s.sourceId].map { s.sourceOut - max(s.sourceIn, $0) } ?? 0
            return s.outputStart...max(s.outputStart, missing > 0.1 ? s.outputEnd - s.pace.length(from: s.sourceOut - missing, to: s.sourceOut) : s.outputEnd)
        }
        for c in timeline.cutaways where c.kind == "motion"
            || ((c.transformKeyframes ?? []).isEmpty && c.fillsCanvas(transform: c.transform ?? OverlayTransform())) {
            covered.append(c.outputStart...max(c.outputStart, c.outputEnd))
        }
        covered.sort { $0.lowerBound < $1.lowerBound }
        var out: [ExportIssue] = [], end = 0.0
        func note(until next: Double) {
            // Less than a frame is rounding.
            guard next - end > 1 / timeline.fps + 1e-6 else { return }
            out.append(ExportIssue(kind: .blackGap, message: "No picture for \(Format.number(next - end, 1)) s.", time: end))
        }
        for range in covered {
            note(until: range.lowerBound)
            end = max(end, range.upperBound)
        }
        note(until: timeline.duration)
        return out
    }

    /// Captions that show the original in a translated video, or a translation of something else.
    static func untranslated(_ content: SessionContent) -> [ExportIssue] {
        guard let language = content.shownTranslation, !content.shownCaptions.isEmpty else { return [] }
        let units = content.translation(language)
        func issue(_ units: [CaptionTranslations.Unit], _ what: String) -> ExportIssue? {
            units.first.map { ExportIssue(kind: .untranslated, message: "\(counted(units.count, "caption")) \(what).", time: content.captions[$0.index].outputStart) }
        }
        let missing = units.filter { content.captions[$0.index].translation == nil }
        return [issue(missing, "\(missing.count == 1 ? "has" : "have") no \(language.name) translation"),
                issue(units.filter(\.isStale), "changed after \(units.count(where: \.isStale) == 1 ? "it was" : "they were") translated")].compactMap { $0 }
    }

    static func fastCaptions(_ items: [CaptionItem]) -> [ExportIssue] {
        // A translation over several captions is read all that time.
        var captions: [CaptionItem] = []
        for item in items {
            if item.continues, let last = captions.last, item.outputStart - last.outputEnd < 1e-6 { captions[captions.count - 1].outputEnd = item.outputEnd } else { captions.append(item) }
        }
        let fast = captions.filter { c in
            let length = TextPieces.width(c.shownText.filter { !$0.isWhitespace })
            return length > 0 && c.outputEnd - c.outputStart < max(shortestCaption, Double(length) / charactersPerSecond) - 1e-6
        }
        guard let first = fast.first else { return [] }
        let shown = Format.number(first.outputEnd - first.outputStart, 2)
        let message = fast.count == 1 ? "“\(first.shownText)” shows for only \(shown) s."
            : "\(fast.count) captions are too short to read, first “\(first.shownText)” (\(shown) s)."
        return [ExportIssue(kind: .fastCaption, message: message, time: first.outputStart)]
    }

    private static func sound(_ content: SessionContent, platform: String?) -> [ExportIssue] {
        let project = content.inputs.project, mix = project.audioMix?.forPlatform(platform)
        let withSound = Set(project.sources.filter { $0.hasAudio != false }.map(\.id))
        let camera = mix?.camera.muted != true
            && content.timeline.segments.contains { $0.includeAudio != false && withSound.contains($0.sourceId) }
        let overlays = content.timeline.cutaways.contains { $0.includeAudio == true }
        guard !content.timeline.segments.isEmpty, !camera, !overlays, mix?.tracks.contains(where: { !$0.level.muted }) != true else { return [] }
        return [ExportIssue(kind: .noSound, message: "The video has no sound.", time: nil)]
    }

    /// A microphone lined up with a camera whose own sound still plays: the voice is heard twice and sounds hollow.
    private static func doubledVoice(_ content: SessionContent, platform: String?) -> [ExportIssue] {
        let project = content.inputs.project
        guard let mix = project.audioMix?.forPlatform(platform), !mix.camera.muted else { return [] }
        for track in mix.tracks where !track.level.muted {
            // Room sound kept far below the microphone is a choice.
            guard let id = track.referenceSource, mix.camera.gainDB > track.level.gainDB - 15,
                  project.sources.first(where: { $0.id == id })?.hasAudio != false,
                  let clip = content.timeline.segments.first(where: { $0.sourceId == id && $0.includeAudio != false }) else { continue }
            return [ExportIssue(kind: .doubledVoice, message: "The voice plays twice, from the camera and from \(track.name). Mute the camera in the mixer.",
                                time: clip.outputStart)]
        }
        return []
    }

    /// Pictures from a search whose license is unknown or asks for a credit.
    private static func licenses(_ content: SessionContent, projectDir: URL) -> [ExportIssue] {
        var used = content.timeline.cutaways.compactMap { c in
            content.inputs.cutawayAssets[c.id].map { (title: title(c.id, content), file: $0, time: Double?.some(c.outputStart)) }
        }
        let project = content.inputs.project
        if project.layout == .cutout, let asset = project.typedBackground?.asset {
            used.append((title: "The background", file: projectDir.appendingPathComponent(asset), time: nil))
        }
        var seen = Set<String>()
        return used.compactMap { item in
            guard seen.insert(item.file.path).inserted, let source = AssetSource.load(for: item.file),
                  !["local", "motion"].contains(source.service), let text = licenseNote(source) else { return nil }
            return ExportIssue(kind: .license, message: "\(item.title): \(text)", time: item.time)
        }
    }

    /// Silent only for a license known to ask for nothing.
    static func licenseNote(_ source: AssetSource) -> String? {
        let license = source.license?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Openverse writes "BY-SA 4.0", Commons "CC BY-SA 4.0" or "Public domain".
        let words = license.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let terms = words.first == "cc" ? Array(words.dropFirst()) : words
        if words.first == "cc0" || ["0", "zero", "pdm"].contains(terms.first ?? "") || words.starts(with: ["public", "domain"])
            || words.starts(with: ["no", "restrictions"]) { return nil }
        guard terms.first == "by" else {
            let known = license.isEmpty || license.lowercased().hasPrefix("unknown") ? "" : ", license: \(license)"
            return "check that you may use it (from \(source.service)\(known))."
        }
        // Openverse's sentence goes on with the license and a link.
        let author = source.attribution?.components(separatedBy: " is licensed ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limits = terms.contains("nc") ? " Not for commercial use." : terms.contains("nd") ? " It may not be changed." : ""
        return "\(license), credit \(author.isEmpty ? "the author" : String(author.prefix(80))).\(limits)"
    }

    private static func title(_ id: String, _ content: SessionContent) -> String {
        content.inputs.project.cutaways.first { $0.id == id }?.title ?? id
    }
}
