import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation

/// Where an agent saw something in a clip's picture.
public struct MaskSpot: Sendable, Equatable {
    /// Timeline seconds of the picture it was seen in.
    public var time: Double
    /// Its outline in picture fractions: a box, or three or more corners in order around it.
    public var points: [PicturePoint]
    /// The outline was given as a box.
    public var isBox: Bool

    public init(time: Double, box: NormalizedRect) { self.time = time; points = box.corners; isBox = true }
    public init(time: Double, points: [PicturePoint]) { self.time = time; self.points = points; isBox = false }

    var isValid: Bool {
        let box = NormalizedRect.around(points)
        return points.count >= 3 && points.count <= 400 && points.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 3 && abs($0.y) < 3 }
            && box.width > 0.002 && box.height > 0.002 && box.maxX > 0 && box.maxY > 0 && box.x < 1 && box.y < 1
    }
}

/// How a new mask looks.
public struct MaskLook: Sendable, Equatable {
    public enum Style: String, Sendable, CaseIterable { case highlight, ring, underline }
    public var style: Style
    /// Oval instead of a box with soft corners.
    public var round: Bool
    public var color: String?

    public init(style: Style = .highlight, round: Bool = false, color: String? = nil) { self.style = style; self.round = round; self.color = color }

    func apply(to mark: inout PictureHighlight) {
        switch style {
        case .highlight:
            mark.shape = .spotlight; mark.soft = 0.03; mark.draw = 0.4
            mark.round = round ? true : nil
        case .ring:
            mark.shape = round ? .ellipse : .box; mark.draw = 0.6
            // The line goes around the thing, not over its edge.
            mark.grow = 1.06
        case .underline: mark.shape = .underline; mark.draw = 0.4
        }
        if let color { mark.color = color }
    }
}

/// `eday look` and `eday mask`: marks that stay on a thing in the picture. Times are timeline seconds.
extension AgentEdits {
    /// Writes the clip's own picture with a grid of picture fractions to `derived/agent-look.png`.
    public func look(_ id: String, at time: Double?, region: NormalizedRect?) async throws(PipelineError) -> (url: URL, lines: [String]) {
        let clip = try MarkClip.find(id, in: try await open().content)
        guard let file = clip.url else { throw .user("the file of \(id) is missing") }
        let at = time ?? (clip.start + clip.end) / 2, local = try clip.local(at)
        if !clip.isPhoto { try await MarkFollower.checkLength(clip, file) }
        let region = region ?? .full
        guard region.width > 0.01, region.height > 0.01, region.x >= 0, region.y >= 0, region.maxX <= 1.0001, region.maxY <= 1.0001 else {
            throw .user("--region is x,y,width,height inside 0–1")
        }
        let whole: CGImage
        do throws(MediaError) {
            // Enough pixels for the part that is shown.
            let part = min(region.width, region.height, clip.crop.width, clip.crop.height, 0.6)
            whole = try await SourceStill.image(file, time: clip.isPhoto ? nil : clip.fileTime(local), maxSize: LookPicture.longSide / part)
        } catch { throw .media(error) }
        let w = Double(whole.width), h = Double(whole.height), crop = clip.crop
        guard let picture = crop == .full ? whole
            : whole.cropping(to: CGRect(x: crop.x * w, y: crop.y * h, width: crop.width * w, height: crop.height * h))
        else { throw .user("Cannot crop the picture.") }
        let url = projectDir.appendingPathComponent("derived/agent-look.png")
        try LookPicture.write(LookPicture.draw(picture, region: region), to: url)
        return (url, [url.path, "\(id) at \(Format.number(at, 2)) s, the clip's own picture. Labels are picture fractions from the top left"])
    }

    /// Marks a thing and follows it through the clip. `from` and `until` nil = the whole clip.
    public func addMask(_ id: String, name: String?, spot: MaskSpot, look: MaskLook, from: Double?, until: Double?,
                        following: Bool = true) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open(), clip = try MarkClip.find(id, in: opened.content), before = clip.marks(in: opened.project)
        guard spot.isValid else { throw .user("Point at it with a box x,y,w,h or three or more corners, in picture fractions") }
        let seed = MarkSeed(time: try clip.local(spot.time), rect: .around(spot.points), points: spot.isBox ? nil : spot.points)
        var mark = PictureHighlight(id: MarkClip.freshID(before), rect: seed.rect, start: try from.map { t throws(PipelineError) in try clip.local(t) } ?? clip.shown.lowerBound)
        mark.end = try until.map { t throws(PipelineError) in try clip.local(t) }
        mark.points = seed.points
        mark.name = name.flatMap(Cutaway.cleanName)
        look.apply(to: &mark)
        var notes: [String] = []
        if following, !clip.standsStill {
            let found = try await follower.follow([seed], on: clip)
            mark.path = found.path
            notes = found.notes
        }
        guard mark.isValid else { throw .user("Invalid mark: until comes after from, color is #RRGGBB") }
        return try await saveMask(mark, on: clip, before: before, opened, note: "marked \(mark.title) on \(id) as \(mark.id)", lines: notes)
    }

    /// Says where the thing really is at another moment, and follows it again from every moment known.
    public func fixMask(_ id: String, mark markID: String, spot: MaskSpot) async throws(PipelineError) -> AgentEditResult {
        guard spot.isValid else { throw .user("Point at it with a box x,y,w,h or corners, in picture fractions") }
        let opened = try await open(), clip = try MarkClip.find(id, in: opened.content), before = clip.marks(in: opened.project)
        var mark = try Self.mark(markID, in: before, clip: id)
        let seed = MarkSeed(time: try clip.local(spot.time), rect: .around(spot.points), points: spot.isBox ? nil : spot.points)
        var notes: [String] = []
        if clip.standsStill { mark.path = nil }
        if let path = mark.path {
            let found = try await follower.follow(path.seeds.filter { abs($0.time - seed.time) > 0.1 } + [seed], on: clip)
            mark.path = found.path
            notes = found.notes
            // The outline drawn is the one of the first moment.
            if let first = found.path.seeds.first { mark.rect = first.rect; mark.points = first.points }
        } else {
            mark.rect = seed.rect; mark.points = seed.points
        }
        return try await saveMask(mark, on: clip, before: before, opened, note: "corrected \(mark.title) (\(markID)) on \(id)", lines: notes)
    }

    /// Follows a mark again after its clip was trimmed longer, or makes a mark that stood still follow what is under it.
    public func followMask(_ id: String, mark markID: String) async throws(PipelineError) -> AgentEditResult {
        let opened = try await open(), clip = try MarkClip.find(id, in: opened.content), before = clip.marks(in: opened.project)
        var mark = try Self.mark(markID, in: before, clip: id)
        let seeds = mark.path?.seeds ?? [MarkSeed(time: min(max(mark.start, clip.shown.lowerBound), clip.shown.upperBound), rect: mark.rect, points: mark.points)]
        let found = try await follower.follow(seeds, on: clip)
        mark.path = found.path
        return try await saveMask(mark, on: clip, before: before, opened, note: "followed \(mark.title) (\(markID)) on \(id)", lines: found.notes)
    }

    /// The finished picture at moments through the mark, `derived/agent-mask.png`.
    public func maskSheet(_ id: String, mark markID: String?, frames: Int = 8) async throws(PipelineError) -> (url: URL, lines: [String]) {
        let opened = try await open(), clip = try MarkClip.find(id, in: opened.content), marks = clip.marks(in: opened.project)
        guard !marks.isEmpty else { throw .user("no marks on \(id)") }
        let wanted = try markID.map { m throws(PipelineError) in [try Self.mark(m, in: marks, clip: id)] } ?? marks
        let shown = clip.shown
        let low = max(shown.lowerBound, wanted.map(\.start).min() ?? 0), high = min(shown.upperBound, wanted.map { $0.end ?? .infinity }.max() ?? .infinity)
        guard high > low else { throw .user("that mark is outside what the clip shows") }
        let count = max(2, min(12, frames)), step = (high - low) / Double(count)
        let times = (0..<count).map { clip.output(low + step * (Double($0) + 0.5)) }
        let images = try await StillFrame.images(content: opened.content, atOutput: times)
        let url = projectDir.appendingPathComponent("derived/agent-mask.png")
        try GradeSheet.write(zip(times, images).map { .init(label: Format.number($0, 2) + " s", images: [$1]) }, to: url, width: 230)
        return (url, [url.path, "look at every picture: is the mark on the thing, all through? Else eday mask fix"])
    }

    static func mark(_ id: String, in marks: [PictureHighlight], clip: String) throws(PipelineError) -> PictureHighlight {
        guard let mark = marks.first(where: { $0.id == id }) else {
            throw .user("no mark '\(id)' on \(clip)" + (marks.isEmpty ? " (it has none)" : " (marks: \(marks.map(\.id).joined(separator: ", ")))"))
        }
        return mark
    }

    /// Following takes a while: edits elsewhere meanwhile are fine, edits to this clip are not.
    private func saveMask(_ mark: PictureHighlight, on clip: MarkClip, before: [PictureHighlight], _ opened: Opened, note: String,
                          lines: [String]) async throws(PipelineError) -> AgentEditResult {
        let saved = try await opened.session.edit(command: "mask") { project, content throws(PipelineError) in
            guard let now = try? MarkClip.find(clip.id, in: content), now == clip, now.marks(in: project) == before else { throw ProjectSession.staleEdit }
            var marks = before
            if let i = marks.firstIndex(where: { $0.id == mark.id }) { marks[i] = mark } else { marks.append(mark) }
            try MarkClip.set(marks, on: clip.id, in: &project)
            return note
        }
        var out = ["\(note) (v\(saved.version))"] + lines
        if let path = mark.path, let first = path.keys.first, let last = path.keys.last {
            let missing = max(first.time - clip.shown.lowerBound, clip.shown.upperBound - last.time)
            if missing > 0.15 { out.append("followed only \(Format.number(clip.output(first.time), 1))–\(Format.number(clip.output(last.time), 1)) s of the clip") }
        }
        return AgentEditResult(version: saved.version, id: mark.id, lines: out)
    }
}

extension PictureHighlight {
    /// What it marks, or its id.
    public var title: String { name ?? id }
}
