import CoreGraphics
import EditDayCore
import EditDayMedia
import EditDayPipeline
import Foundation
import Observation

/// Grading in one open project. A drag changes `draft` and is drawn into the running preview at once; letting go saves
/// it as one undo step. Only the control that moved is written (`GradeChange`), so clips graded together, and edits an
/// agent makes meanwhile, keep the rest of their grade.
@MainActor @Observable
final class ColorModel {
    enum Scope: String, CaseIterable, Identifiable, Sendable {
        case clip = "Clip", footage = "Footage", video = "Video"
        var id: String { rawValue }
        var help: String {
            switch self {
            case .clip: "The selected clips, or the one at the playhead"
            case .footage: "Every clip of the same file, so jump cuts match"
            case .video: "One grade over the clips you choose"
            }
        }
    }

    var scope: Scope = .clip { didSet { if scope != oldValue { retarget() } } }
    /// The clip whose values are shown (also for `footage`); nil when there is none to grade.
    private(set) var clip: GradeClip?
    private(set) var targets: [GradeTarget] = []
    /// The grade shown in the panel, with what is not saved yet.
    private(set) var draft = ColorAdjust()
    /// The grades of the other clips graded with it.
    private var others: [ColorAdjust] = []
    /// Counts up when something else is graded; a number half typed for the last clip must not land on the next.
    private(set) var subject = 0
    /// What the last tool did, when the sliders do not show it.
    var notice: String?
    /// What the whole video's grade can be drawn on, one row per file.
    private(set) var footage: [GradedFile] = []
    /// Chosen but not saved yet, with the save it waits for.
    var choosing: [GradeTarget: (use: Bool, save: Int)] = [:]
    /// Shows the edit without any grade. Never saved, never exported.
    var bypass = false { didSet { if bypass != oldValue { preview() } } }
    private(set) var copied: ColorAdjust?
    private(set) var looks: [ColorLook] = ColorLook.builtIn
    private(set) var lookImages: [String: CGImage] = [:]
    private(set) var correcting = false

    @ObservationIgnored private(set) weak var project: ProjectModel?
    @ObservationIgnored private(set) var clips: [GradeClip] = []
    @ObservationIgnored private var saved: [GradeTarget: ColorAdjust] = [:]
    /// The drag in progress. Every step sets its control outright, so the last one is all of it.
    @ObservationIgnored private var dragged: GradeChange?
    /// Let go but not saved yet, oldest first.
    @ObservationIgnored private var pending: [(id: Int, change: GradeChange)] = []
    @ObservationIgnored var saves = 0
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var previewWanted = false
    @ObservationIgnored private var lookTask: Task<Void, Never>?
    @ObservationIgnored private var lookScene: LookScene?
    @ObservationIgnored private let library = LookLibrary()

    func attach(to project: ProjectModel) {
        self.project = project
        project.playback.installed = { [weak self] in self?.previewReplaced() }
        contentChanged()
    }

    func close() {
        previewTask?.cancel()
        lookTask?.cancel()
        project = nil
    }

    // MARK: - What is graded

    func contentChanged() {
        clips = project?.content.gradeClips ?? []
        let files = GradedFile.all(clips)
        if files != footage { footage = files }
        var grades = Dictionary(clips.map { ($0.target, $0.grade) }, uniquingKeysWith: { a, _ in a })
        grades[.video] = project?.content.inputs.project.grade
        // Undone, or changed by someone else: what the last tool said no longer holds.
        if grades != saved, pending.isEmpty { notice = nil }
        saved = grades
        retarget()
    }

    /// The project's grades changed and nothing else did: they are drawn into the running preview. After any other
    /// edit the old preview keeps its own, since clips may be gone, until the new one is installed.
    func gradesChanged() { preview() }

    /// Follows the selection and the playhead. Not during a drag: the clip under the hand stays the one changed.
    func retarget() {
        guard let project, dragged == nil else { return }
        let selected = Set(project.timeline.selection.targets.compactMap(Self.target))
        let time = project.playback.time
        let picked = clips.filter { selected.contains($0.target) }
        let primary = project.timeline.selection.primary.flatMap(Self.target)
        // In a gap the panel keeps its clip, or takes the last one before it.
        let chosen = picked.first { $0.target == primary } ?? picked.first
        let shown = chosen ?? clips.filter { $0.start <= time && time < $0.end }.max { $0.lane < $1.lane }
        let next = shown ?? clips.first { $0.id == clip?.id } ?? clips.last { $0.start <= time } ?? clips.first
        let wanted: [GradeTarget] = switch scope {
        case .video: clips.isEmpty ? [] : [.video]
        case .footage: next.map { clips.sameFootage(as: $0.target) } ?? []
        case .clip: picked.isEmpty ? next.map { [$0.target] } ?? [] : picked.map(\.target)
        }
        if next != clip { clip = next }
        let moved = wanted != targets
        if moved { targets = wanted; subject += 1; notice = nil }
        load(replacing: moved)
        drawLooks()
    }

    private func load(replacing: Bool) {
        let shown = shownTarget
        let now = shown.map(grade) ?? ColorAdjust()
        // A curve point still on the line is not saved, but stays in the hand until something else is graded.
        if replacing || draft.clamped != now.clamped { draft = now }
        let rest = targets.filter { $0 != shown }.map(grade)
        if others != rest { others = rest }
    }

    private var shownTarget: GradeTarget? { scope == .video ? targets.first : clip?.target }

    /// A grade as it will be once everything pending is saved.
    private func grade(of target: GradeTarget) -> ColorAdjust {
        pending.reduce(saved[target] ?? ColorAdjust()) { $1.change.applied(to: $0, of: target) }
    }

    /// Whether `test` holds for any clip graded here, so a reset is offered when only a hidden one needs it.
    func any(_ test: (ColorAdjust) -> Bool) -> Bool { test(draft) || others.contains(where: test) }

    private static func target(_ target: PrecisionTarget) -> GradeTarget? {
        switch target {
        case .picture(let id): .cut(id)
        case .graphic(let id): .overlay(id)
        case .caption, .audio: nil
        }
    }

    var canGrade: Bool { !targets.isEmpty }

    /// The clip shown is not the picture in the preview.
    var isOffscreen: Bool {
        guard scope != .video, let project, let clip else { return false }
        return !(clip.start <= project.playback.time && project.playback.time < clip.end)
    }

    func showClip() {
        guard let project, let clip else { return }
        project.playback.seek(to: clip.start + min(0.5, (clip.end - clip.start) / 2))
    }

    // MARK: - Changing it

    typealias Edit = @Sendable (inout ColorAdjust) -> Void

    /// One step of a drag: `edit` sets the control outright. `end` saves the whole drag.
    func drag(_ edit: @escaping Edit) {
        guard canGrade else { return }
        dragged = GradeChange(targets) { edit(&$1) }
        if notice != nil { notice = nil }
        if bypass { bypass = false }
        edit(&draft)
        preview()
    }

    func end() {
        guard let change = dragged else { return }
        dragged = nil
        save(change)
    }

    /// A change that is complete at once: a reset, a look.
    func change(_ edit: @escaping Edit) {
        drag(edit)
        end()
    }

    /// Saves after what is already waiting. False when it changes nothing.
    @discardableResult
    func save(_ change: GradeChange, note: String? = nil) -> Bool {
        guard let project, change.targets.contains(where: { target in
            let now = grade(of: target)
            return change.applied(to: now, of: target).clamped != now.clamped
        }) else {
            retarget()
            return false
        }
        saves += 1
        let id = saves, earlier = saveTask
        pending.append((id, change))
        retarget()
        saveTask = Task { [weak self, weak project] in
            await earlier?.value
            _ = await project?.commit { session throws(PipelineError) in try await session.regrade(change, note: note) }
            guard let self else { return }
            self.pending.removeAll { $0.id == id }
            self.retarget()
            self.preview()
        }
        return true
    }

    // MARK: - Showing it

    private func previewReplaced() {
        // It was built from the grades of a moment ago.
        preview()
        tapScopes()
    }

    /// Bakes and shows the newest state; states that come while one is being baked are skipped, not queued.
    func preview() {
        previewWanted = true
        guard previewTask == nil else { return }
        previewTask = Task { [weak self] in
            while let self, self.previewWanted, !Task.isCancelled, let timeline = self.liveTimeline() {
                self.previewWanted = false
                let grades = await Task.detached(priority: .userInitiated) { GradeSet(timeline) }.value
                guard !Task.isCancelled else { return }
                self.project?.playback.regrade(grades)
                // Time for the frame to be drawn: a newer request would cancel it.
                try? await Task.sleep(for: .milliseconds(33))
            }
            self?.previewTask = nil
        }
    }

    private func liveTimeline() -> RenderTimeline? {
        guard var timeline = project?.content.timeline else { return nil }
        if bypass { return timeline.ungraded }
        for item in pending { item.change.apply(to: &timeline) }
        dragged?.apply(to: &timeline)
        return timeline
    }

    // MARK: - Scopes

    private(set) var scopeImage: CGImage?
    var scopeKind: ScopeKind = ScopeKind(rawValue: UserDefaults.standard.string(forKey: "colorScope") ?? "") ?? .waveform {
        didSet {
            UserDefaults.standard.set(scopeKind.rawValue, forKey: "colorScope")
            if let lastFrame { show(lastFrame) }
        }
    }
    /// Frames are only copied while scopes are on screen.
    private var scopesVisible: Bool { scopeViews > 0 }
    /// Counted: when the panels are laid out anew, the new view can appear before the old one goes.
    @ObservationIgnored private var scopeViews = 0
    @ObservationIgnored private var lastFrame: FrameTap.Frame?
    @ObservationIgnored private var frames = 0

    func scopes(shown: Bool) {
        let before = scopesVisible
        scopeViews = max(0, scopeViews + (shown ? 1 : -1))
        if scopesVisible != before { tapScopes() }
    }

    private func tapScopes() {
        guard scopesVisible else { project?.playback.tapFrames(nil); return }
        project?.playback.tapFrames { [weak self] frame in Task { @MainActor in self?.show(frame) } }
    }

    func show(_ frame: FrameTap.Frame) {
        lastFrame = frame
        frames += 1
        let kind = scopeKind, number = frames
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                Self.image(ScopePlot(kind, rgba: frame.rgba, width: frame.width, height: frame.height))
            }.value
            // A newer one may have been quicker.
            if let self, self.frames == number { self.scopeImage = image }
        }
    }

    nonisolated static func image(_ plot: ScopePlot) -> CGImage? {
        guard let data = CGDataProvider(data: Data(plot.rgba) as CFData) else { return nil }
        return CGImage(width: plot.width, height: plot.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: plot.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Tools

    func toggleLook(_ look: ColorLook) {
        let chosen = draft.look?.name == look.name, amount = draft.look?.amount ?? 1
        // At 0% the new look would seem not to work.
        change { $0.look = chosen ? nil : look.applied(amount: amount < 0.01 ? 1 : amount) }
    }

    func reset() { change { $0 = ColorAdjust() } }
    func copy() { copied = draft.clamped }
    func paste() { if let copied { change { $0 = copied } } }

    /// This grade on every clip, as one step.
    func applyToAllClips() {
        guard scope != .video else { return }
        let grade = draft.clamped
        if save(GradeChange(clips.map(\.target)) { $1 = grade }) { preview() } else { notice = "Every clip already has this grade" }
    }

    /// Corrects the clips graded here, or every clip when the whole video is (its own grade is for the look).
    func auto() {
        guard let project, !correcting else { return }
        let wanted = Set(targets), whole = scope == .video
        let chosen = whole ? clips.filter { $0.media != nil } : clips.filter { wanted.contains($0.target) }
        guard !chosen.isEmpty else { notice = "No footage to correct"; return }
        correcting = true
        notice = nil
        Task {
            let found = GradeMeasuring.corrections(await GradeMeasuring.measure(chosen))
            correcting = false
            guard !found.isEmpty else {
                project.errorMessage = chosen.count == 1 ? "Could not read a frame from this clip." : "Could not read a frame from these clips."
                return
            }
            // Only the correction: a wheel moved while it was measuring stays.
            let changed = save(GradeChange(found.keys) { target, grade in
                if let correction = found[target] { grade = GradeAuto.taking(correction, into: grade) }
            }, note: "Auto corrected")
            if changed { preview() }
            notice = !changed ? "Already well balanced" : whole ? "Corrected \(found.count) clip\(found.count == 1 ? "" : "s"), see Clip for the values" : nil
        }
    }

    /// The look of the user's that saving under this name would replace.
    func savedLook(named name: String) -> ColorLook? { library.saved(named: name) }

    func saveLook(named name: String) {
        do throws(PipelineError) {
            let look = try library.save(name: name, grade: draft, replacing: true)
            drawLooks(again: true)
            notice = "Saved \(look.name) to Looks"
        } catch { project?.errorMessage = error.message }
    }

    func removeLook(_ look: ColorLook) {
        do throws(PipelineError) { try library.remove(look); drawLooks(again: true) } catch { project?.errorMessage = error.message }
    }

    func isSaved(_ look: ColorLook) -> Bool { !ColorLook.builtIn.contains(look) }

    /// What the thumbnails show; they are drawn again only when it changes.
    private struct LookScene: Equatable {
        let url: URL?
        /// The grade under the one that takes the look, that one, and the one over it.
        let under: ColorAdjust?, own: ColorAdjust, over: ColorAdjust?
    }

    private func lookScene(_ clip: GradeClip) -> LookScene {
        var own = draft
        own.look = nil
        if scope == .video { return LookScene(url: clip.url, under: clip.grade, own: own, over: nil) }
        return LookScene(url: clip.url, under: nil, own: own, over: clip.takesVideoGrade ? project?.content.inputs.project.grade : nil)
    }

    /// Each look on a frame of the clip shown, with the other grades it has, as the preview would show it.
    func drawLooks(again: Bool = false, now: Bool = false) {
        guard let clip, now || project?.panels.isOpen(.colors) == true, project?.playback.isPlaying != true else { return }
        let scene = lookScene(clip)
        guard again || now || scene != lookScene else { return }
        lookScene = scene
        lookTask?.cancel()
        let library = library
        lookTask = Task { [weak self] in
            if !now { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            let (looks, images) = await Task.detached(priority: .utility) { () -> ([ColorLook], [String: CGImage]) in
                let looks = library.all
                guard let frame = await GradeMeasuring.measure([clip], at: [0.5]).first?.frames.first else { return (looks, [:]) }
                var images: [String: CGImage] = [:]
                for look in looks {
                    var own = scene.own
                    own.look = look.applied()
                    images[look.id] = GradeRenderer.image(frame, grades: [scene.under, own, scene.over])
                }
                return (looks, images)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.looks = looks
            self.lookImages = images
        }
    }

    /// For snapshots, which cannot wait for a player.
    func prepareStill(_ frame: CGImage?) async {
        drawLooks(now: true)
        await lookTask?.value
        if let frame, let pixels = GradeRenderer.pixels(of: frame) {
            scopeImage = Self.image(ScopePlot(scopeKind, rgba: pixels.rgba, width: pixels.width, height: pixels.height))
        }
    }
}
