import EditDayCore
import EditDayPipeline
import Foundation
import Observation

/// The creator styles as one project uses them: saving one from it, and editing it in one (ADR 0060).
@MainActor @Observable
final class StylesModel {
    enum Sheet: String, Identifiable {
        case save, apply, report
        var id: String { rawValue }
    }

    @ObservationIgnored weak var project: ProjectModel?
    var sheet: Sheet?
    private(set) var styles: [CreatorStyle] = []
    /// Files that cannot be read, or what went wrong with the last click.
    private(set) var problem: String?
    private(set) var defaultID: String?
    var picked: String?
    /// The parts that will be applied.
    var parts: Set<StylePart> = []
    /// What saving would keep.
    private(set) var draft: StyleParts?
    private(set) var report: StyleReport?

    var style: CreatorStyle? { styles.first { $0.id == picked } }

    init() {}

    /// For snapshots.
    init(styles: [CreatorStyle], parts: Set<StylePart>, draft: StyleParts? = nil, report: StyleReport? = nil, problem: String? = nil) {
        (self.styles, self.parts, self.draft, self.report, self.problem) = (styles, parts, draft, report, problem)
        (picked, defaultID) = (styles.first?.id, styles.first?.id)
    }

    private var library: StyleLibrary { StyleLibrary(paths: project?.paths ?? EditDayPaths()) }

    /// There is footage and nothing on the timeline, as when it came from the phone.
    var offersEdit: Bool {
        guard let project, project.workflowProgress == nil else { return false }
        return project.content.timeline.segments.isEmpty && !project.content.inputs.project.sources.isEmpty
    }

    func open(_ sheet: Sheet) {
        guard let project else { return }
        reload()
        switch sheet {
        case .apply:
            picked = defaultID ?? styles.first?.id
            parts = ApplyStyle.usualParts(for: project.content.inputs.project)
        case .save:
            draft = nil
            let library = library, dir = project.directory
            Task {
                let read: Result<StyleParts, PipelineError> = await Task.detached {
                    do throws(PipelineError) { return .success(try library.read(from: dir, named: "draft").parts) } catch { return .failure(error) }
                }.value
                switch read {
                case .success(let parts): draft = parts
                case .failure(let error): (draft, problem) = (StyleParts(), error.message)
                }
            }
        case .report: break
        }
        self.sheet = sheet
    }

    private func reload() {
        let found = library.list()
        (styles, problem, defaultID) = (found.styles, found.problems.first, library.defaultStyle?.id)
        if style == nil { picked = defaultID ?? styles.first?.id }
    }

    /// Nil = no style of that name yet.
    func existing(_ name: String) -> CreatorStyle? { styles.first { $0.id == CreatorStyle.slug(name) } }

    func save(name: String, asDefault: Bool) {
        guard let project else { return }
        attempt { () throws(PipelineError) in
            let style = try library.read(from: project.directory, named: name)
            // The button said Replace when there was one.
            try library.save(style, replacing: existing(name) != nil, from: project.directory)
            if asDefault { try library.setDefault(style) }
            sheet = nil
            project.statusLine = "Saved the style “\(style.name)”"
        }
    }

    func setDefault(_ on: Bool) { attempt { () throws(PipelineError) in try library.setDefault(on ? style : nil) } }

    func delete() {
        guard let style else { return }
        attempt { () throws(PipelineError) in _ = try library.remove(named: style.name) }
    }

    private func attempt(_ work: () throws(PipelineError) -> Void) {
        do throws(PipelineError) {
            try work()
            reload()
        } catch { problem = error.message }
    }

    /// Runs behind the closed sheet, with its progress in the top bar; then says what was done.
    func apply() {
        guard let project, let style, project.workflowProgress == nil else { return }
        sheet = nil
        project.runStyle(style, parts: parts) { [weak self] report in
            self?.report = report
            self?.sheet = .report
        }
    }
}

extension ProjectModel {
    func runStyle(_ style: CreatorStyle, parts: Set<StylePart>, done: @escaping (StyleReport) -> Void) {
        guard workflowProgress == nil else { return }
        playback.pause()
        workflowProgress = "Editing in “\(style.name)”…"
        let paths = paths, dir = directory, before = base
        var stop: (() -> Void)?
        var stopped = false
        let job = work.begin("Editing in “\(style.name)”", cancel: { stopped = true; stop?() })
        let report = work.stepReporter(job)
        let worker = Task.detached { () -> Result<StyleReport, PipelineError> in
            do throws(PipelineError) {
                return .success(try await ApplyStyle(paths: paths).run(style, parts: parts, projectDir: dir, expected: before) { step, part in report(step, part ?? 0) })
            } catch { return .failure(error) }
        }
        stop = { worker.cancel() }
        Task {
            let result = await worker.value
            _ = await session.reload()
            await sync()
            workflowProgress = nil
            work.end(job)
            switch result {
            case .success(let report): done(report)
            case .failure(let error):
                if stopped { statusLine = "Stopped. The edit is as it was." } else { errorMessage = error.message }
            }
        }
    }
}
