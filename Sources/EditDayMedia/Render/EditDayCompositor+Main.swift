import AVFoundation
import CoreImage
import EditDayCore

/// What drawing one frame needs besides the clip.
struct FrameContext {
    let request: AVAsynchronousVideoCompositionRequest
    let instruction: EditDayInstruction
    var canvas: CGSize
    let grades: GradeSet
    let steady: SteadySet
    /// Set while the speaker's part of a split screen is drawn: `canvas` is then that part, and there are no graphics.
    var split: SplitLayout?
    /// Strokes and sharpening are measured on the whole video, always.
    var whole: CGSize

    init(request: AVAsynchronousVideoCompositionRequest, instruction: EditDayInstruction, canvas: CGSize, grades: GradeSet, steady: SteadySet) {
        self.request = request; self.instruction = instruction; self.canvas = canvas; self.grades = grades; self.steady = steady
        whole = canvas
    }

    /// The speaker's part of `split` as a small canvas, and where it goes.
    func part(_ split: SplitLayout) -> (frame: FrameContext, box: CGRect) {
        var inner = self
        let box = EditDayCompositor.pixels(split.speaker, canvas: canvas)
        (inner.split, inner.canvas) = (split, box.size)
        return (inner, box)
    }

    var time: CMTime { request.compositionTime }
    var bounds: CGRect { CGRect(origin: .zero, size: canvas) }
}

/// An explicitly requested person matte did not arrive.
struct MissingMatte: Error {}

extension EditDayCompositor {
    /// The main track of one frame: backdrop, clip or transition, and the graphics, which stand still whatever the clips do.
    func mainTrack(_ frame: FrameContext) throws(MissingMatte) -> CIImage {
        let clip = frame.instruction.clip, section = frame.instruction.section(for: clip, at: frame.time)
        let graphics = frame.split != nil ? [] : frame.instruction.cutaways.compactMap {
            cutawayImage($0, request: frame.request, renderID: frame.instruction.renderID, canvas: frame.canvas,
                         grades: frame.grades, steady: frame.steady)
        }
        func over(_ image: CIImage) -> CIImage { graphics.reduce(image) { $1.composited(over: $0) } }
        if frame.split == nil, let split = frame.instruction.split {
            // The speaker's part is a small canvas of its own: layout, framing, zoom and a transition happen inside it, for both clips
            // of a join, because the overlay is there or not for both.
            let part = frame.part(split)
            let speaker = try mainTrack(part.frame).cropped(to: part.frame.bounds)
                .transformed(by: CGAffineTransform(translationX: part.box.minX, y: part.box.minY))
            return over(speaker.composited(over: backdrop(section, frame)))
        }
        let behind = section?.putsGraphicsBehind == true
        var base = backdrop(section, frame)
        if behind { base = over(base) }
        let picture = try mainPicture(clip, section: section, frame)
        guard let transition = frame.instruction.transition else {
            let image = picture.map { $0.composited(over: base) } ?? base
            return behind ? image : over(image)
        }

        let look = transition.look(at: frame.time)
        guard let other = transition.other else {
            // The other side is never seen (dip) or not shown.
            let image = Self.mixed(transition, look, own: picture, other: nil, canvas: frame.canvas)?.composited(over: base) ?? base
            return behind ? image : over(image)
        }
        let otherSection = frame.instruction.section(for: other, at: frame.time)
        let otherPicture = try mainPicture(other, section: otherSection, frame)
        if otherSection.looksLike(section) {
            let image = Self.mixed(transition, look, own: picture, other: otherPicture, canvas: frame.canvas)?.composited(over: base) ?? base
            return behind ? image : over(image)
        }
        // Two layouts: each side is a whole picture with its own backdrop. If only one has the graphics behind the
        // person, they belong to the sides too.
        let otherBehind = otherSection?.putsGraphicsBehind == true, inside = behind || otherBehind
        func whole(_ picture: CIImage?, on base: CIImage, behind: Bool) -> CIImage {
            let image = picture.map { $0.composited(over: base) } ?? base
            return inside && !behind ? over(image) : image
        }
        var otherBase = backdrop(otherSection, frame)
        if otherBehind { otherBase = over(otherBase) }
        let image = Self.mixed(transition, look, own: whole(picture, on: base, behind: behind),
                               other: whole(otherPicture, on: otherBase, behind: otherBehind), canvas: frame.canvas) ?? base
        return inside ? image : over(image)
    }

    private func backdrop(_ section: CompositionSection?, _ frame: FrameContext) -> CIImage {
        section.map { Self.sectionBackground($0, bounds: frame.bounds) } ?? CIImage(color: .black).cropped(to: frame.bounds)
    }

    /// A main clip on the canvas: its recording steadied, framed, mirrored and turned in one go, then graded, zoomed by its keys
    /// and marked; that finished picture is placed and faded (`transformedOverlay`, as for overlays), and last comes the layout.
    /// See-through around the person in a cutout section, and around a picture that does not fill the canvas. Nil when nothing
    /// of it is shown.
    func mainPicture(_ clip: MainClip, section: CompositionSection?, _ frame: FrameContext) throws(MissingMatte) -> CIImage? {
        let canvas = frame.canvas, request = frame.request, clip = clip.framed(in: frame.split)
        guard section?.mode != .hidden, clip.isShown, let source = picture(clip.trackID, request) else { return nil }
        let moved = frame.steady.map(cut: clip.cutID, at: clip.sourceTime(at: frame.time))
        let view = clip.framing(at: frame.time, canvas: canvas)
        var person = Self.fill(source, transform: clip.preferredTransform, naturalSize: clip.naturalSize, canvas: canvas, steady: moved, view: view, fits: clip.fits)
        if let id = clip.cutID { person = Self.graded(person, by: frame.grades, of: GradeSet.key(cut: id), strokes: frame.whole.shorterSide) }
        let zoom = clip.zoom(at: frame.time)
        let marks = { self.clipMarks(clip, on: $0, time: frame.time, zoom: zoom, canvas: canvas, whole: frame.whole, renderID: frame.instruction.renderID, steady: moved, view: view) }
        // A clip that fills the canvas, not fading now, is drawn exactly as before there were places and fades.
        let plain = clip.isPlain(at: frame.time), fade = clip.fade(at: frame.time)
        let placed = { (image: CIImage) in
            plain ? image : Self.transformedOverlay(image.cropped(to: frame.bounds), box: frame.bounds, transform: clip.place, canvas: canvas, fade: fade)
        }
        if let strength = clip.blur, clip.leavesRoom(in: section), section?.mode != .cutout, section != nil || clip.cutout?.background == nil {
            // The blurred copy fills the canvas behind picture and layout. A fade takes both to what is behind the clip, as one.
            let around = blurredBackdrop(clip, source, strength: strength, steady: moved, frame)
            let still = { (image: CIImage) in Self.transformedOverlay(image.cropped(to: frame.bounds), box: frame.bounds, transform: clip.place, canvas: canvas) }
            let picture = section.flatMap { sectionSubject($0, person: person, cutout: nil, request: request, canvas: canvas, zoom: zoom, marks: marks, placed: still) }
                ?? still(marks(Self.zoom(person, scale: zoom, canvas: canvas)))
            return Self.transformedOverlay(picture.composited(over: around).cropped(to: frame.bounds), box: frame.bounds, transform: nil, canvas: canvas, fade: fade)
        }
        if let section {
            // In a section the picture is moved and scaled, and its marks with it.
            let subject = sectionSubject(section, person: person, cutout: clip.cutout, request: request, canvas: canvas, zoom: zoom,
                                         steady: moved, view: view, fits: clip.fits, marks: marks, placed: placed)
            if subject == nil, clip.cutout != nil { throw MissingMatte() }
            return subject
        }
        // Without a new place the background is in the picture that fades: a spotlight dims it too, and must not jump at the end.
        if let cutout = clip.cutout, cutout.background != nil,
           let masked = cutoutImage(cutout, person: person, request: request, renderID: frame.instruction.renderID, canvas: canvas,
                                    zoom: zoom, steady: moved, view: view, fits: clip.fits, apart: clip.place?.moves == true,
                                    placed: plain ? nil : { placed(marks($0)) }) {
            return plain ? marks(masked) : masked
        }
        return placed(marks(Self.zoom(person, scale: zoom, canvas: canvas).composited(over: backdrop(nil, frame))))
    }
}

private extension CompositionSection {
    var putsGraphicsBehind: Bool { mode == .cutout && graphicsBehind }
}

private extension CompositionSection? {
    /// The same layout, whatever its times.
    func looksLike(_ other: CompositionSection?) -> Bool {
        guard var mine = self, let other else { return self == nil && other == nil }
        (mine.startMs, mine.endMs) = (other.startMs, other.endMs)
        return mine == other
    }
}
