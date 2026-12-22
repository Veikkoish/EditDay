import EditDayCore
import EditDayGraphics
import Foundation

public struct BlenderRunSummary: Codable, Sendable, Equatable {
    /// False = nothing was rendered: it would not fit the budget, or only the estimate was asked for.
    public var started: Bool
    /// Seconds, measured on three frames of every clip.
    public var estimate: Double
    public var seconds: Double
    public var replaced: [String]
    public var skipped: [String]
    public var failed: [String]
    public var lines: [String]

    /// One clip that could not be rendered. Cancelling and a missing Blender end the whole run instead.
    mutating func fail(_ source: Source, name: String, _ error: PipelineError) throws(PipelineError) {
        if Task.isCancelled { throw .blender(.cancelled) }
        if error == .blender(.cancelled) || error == .blender(.notInstalled) { throw error }
        failed.append(source.id)
        lines.append("failed: \(source.id) \"\(name)\": \(error.message)")
    }
}

/// Medium and final runs: every Blender clip on the timeline, better, each swapped in as soon as it is ready.
extension BlenderShots {
    public struct RunRequest: Sendable {
        public var quality: String
        /// Seconds; nil = 4 minutes for medium, 30 for final.
        public var budget: Double?
        /// Final only: fewer samples than 16, by choice.
        public var samples: Int?
        public var estimateOnly = false
        public init(quality: String) { self.quality = quality }
    }

    /// One clip of the run, with frames `range` of its shot.
    struct Item: Sendable {
        var source: Source
        var name: String
        var recipe: BlenderRecipe
        var range: Range<Int>
        /// Seconds: until the first frame is there, and for each frame after it.
        var start = 0.0, frame = 0.0
        /// Frames made only to measure, dropped when another setting is chosen.
        var measured: URL?
        var frames: Int { BlenderEncoder.rendered(range, step: recipe.step).count }
        func seconds(_ quality: BlenderQuality) -> Double { start + frame * Double(frames) + Double(range.count) * (quality.halfSize ? 0.004 : 0.016) }
    }

    public func run(_ request: RunRequest, progress: Progress? = nil) async throws(PipelineError) -> BlenderRunSummary {
        var wanted = try BlenderQuality.named(request.quality)
        guard ["medium", "final"].contains(wanted.name) else { throw .user("a run is medium or final") }
        if let samples = request.samples {
            guard wanted.name == "final", (1...256).contains(samples) else { throw .user("--samples is for a final run, 1–256") }
            wanted.samples = samples
        }
        let budget = request.budget ?? (wanted.name == "final" ? 1800 : 240)
        guard budget.isFinite, budget > 0 else { throw .user("the budget must be above 0 minutes") }
        let quality = wanted
        return try await jobs.track("Blender \(quality.name) run", project: projectDir) { (report) async throws(PipelineError) in
            let step: BlenderJobBoard.Report = { title, fraction, left in
                progress?(.rendering, fraction)
                report(title, fraction, left)
            }
            let early: @Sendable (BlenderStep) -> Void = { now in
                progress?(now, 0)
                report(now.title, 0, nil)
            }
            return try await workspace.alone(waiting: { early(.waiting) }) { () async throws(PipelineError) in
                early(.measuring)
                return try await run(request, quality: quality, budget: budget, report: step)
            }
        }
    }

    private func run(_ request: RunRequest, quality: BlenderQuality, budget: Double, report: @escaping BlenderJobBoard.Report)
        async throws(PipelineError) -> BlenderRunSummary {
        let began = ContinuousClock.now
        var out = BlenderRunSummary(started: false, estimate: 0, seconds: 0, replaced: [], skipped: [], failed: [], lines: [])
        var notes: [String] = []
        var (items, format) = try await plan(quality, out: &out, notes: &notes)
        guard !items.isEmpty else { return nothing(out, quality: quality, notes: notes) }

        // Medium takes the best setting that fits; final never gets worse by itself.
        var chosen = quality
        let options = quality.name == "medium" ? [(8, 1), (4, 1), (4, 2)] : [(quality.samples, 1)]
        for (n, option) in options.enumerated() {
            (chosen.samples, chosen.step) = option
            for i in items.indices { if let old = items[i].measured { try? FileManager.default.removeItem(at: old); items[i].measured = nil } }
            if n == 2 {  // Same frames, half as many.
                for i in items.indices { items[i].recipe.step = chosen.step }
            } else {
                var measured: [Item] = []
                for item in items {
                    do throws(PipelineError) { measured.append(try await measure(item, quality: chosen, format: format)) } catch {
                        try out.fail(item.source, name: item.name, error)
                    }
                }
                items = measured
                guard !items.isEmpty else { return nothing(out, quality: quality, notes: notes) }
            }
            out.estimate = items.reduce(0) { $0 + $1.seconds(chosen) }
            if out.estimate + (quality.name == "medium" ? Self.seconds(since: began) : 0) <= budget { break }
        }
        let footage = items.reduce(0) { $0 + Double($1.range.count) / format.fps }
        let setting = "\(chosen.samples) samples" + (chosen.step > 1 ? ", every 2nd frame held" : "")
        let size = "\(items.count) clip\(items.count == 1 ? "" : "s"), \(Format.number(footage, 1)) s of footage"
        out.lines.append("\(quality.name) run: \(size), \(setting): about \(Self.minutes(out.estimate))")
        let over = out.estimate > budget
        if request.estimateOnly || (over && quality.name == "final") {
            out.lines += items.map { "  \($0.source.id) \"\($0.name)\": \(Self.minutes($0.seconds(chosen)))" }
            if over {
                out.lines.append("that is over the budget of \(Self.minutes(budget)); nothing was rendered. Ask which they prefer: "
                    + "--budget \(Int((out.estimate * 1.15 / 60).rounded(.up))) for the full quality"
                    + (chosen.samples > 8 ? ", or --samples 8 (a little grainier, about \(Self.minutes(out.estimate * 0.7)))" : ", or fewer clips"))
            }
            out.lines += notes.map { "note: \($0)" }
            return out
        }
        if over { notes.append("this is the fastest medium setting, and still over \(Self.minutes(budget))") }

        out.started = true
        let start = ContinuousClock.now
        var done = 0.0
        for (n, item) in items.enumerated() {
            let share = item.seconds(chosen), before = done, total = out.estimate, title = items.count > 1 ? "\(item.name) (\(n + 1) of \(items.count))" : item.name
            let progress: Progress = { step, fraction in
                let at = (before + share * step.overall(fraction)) / max(total, 0.001)
                report(title, at, max(0, total * (1 - at)))
            }
            do throws(PipelineError) {
                let line = try await finish(item, quality: chosen, format: format, notes: &notes, progress: progress)
                out.replaced.append(item.source.id)
                out.lines.append(line)
            } catch {
                if error == .blender(.cancelled) || Task.isCancelled {
                    throw out.replaced.isEmpty ? .blender(.cancelled)
                        : .user("cancelled after \(out.replaced.count) of \(items.count) clips; the finished ones stay, and the same run continues from here")
                }
                try out.fail(item.source, name: item.name, error)
            }
            done += share
        }
        out.seconds = Self.seconds(since: start)
        if !out.skipped.isEmpty { out.lines.append("unchanged: \(out.skipped.joined(separator: ", "))") }
        out.lines.append("took \(Self.minutes(out.seconds)); each clip is its own undo step")
        out.lines += notes.map { "note: \($0)" }
        return out
    }

    // MARK: - Planning

    private func nothing(_ out: BlenderRunSummary, quality: BlenderQuality, notes: [String]) -> BlenderRunSummary {
        var out = out
        if !out.skipped.isEmpty {
            out.lines.append("nothing \(out.failed.isEmpty ? "" : "else ")to render: \(out.skipped.count) clip\(out.skipped.count == 1 ? " is" : "s are") already \(quality.name) or better")
        } else if out.failed.isEmpty { out.lines.append("no Blender clips on the timeline") }
        out.lines += notes.map { "note: \($0)" }
        return out
    }

    /// The clips that need it, with the part of the shot the timeline shows and half a second to spare on each side.
    /// One that cannot be rendered is reported and left out; the others still are.
    private func plan(_ quality: BlenderQuality, out: inout BlenderRunSummary, notes: inout [String])
        async throws(PipelineError) -> ([Item], EditDayCore.Format) {
        let opened = try await AgentEdits(projectDir: projectDir).open(), project = opened.project, format = project.format
        var items: [Item] = []
        for source in project.sources {
            guard let old = source.blender, Self.isShown(source, project: project, content: opened.content) else { continue }
            let uses = BlenderUse.all(of: source, project: project, timeline: opened.content.timeline)
            let name = Self.title(of: source, in: project)
            var recipe = old
            recipe.samples = quality.samples
            recipe.step = quality.step
            let now: String?
            do throws(PipelineError) { now = try await currentHash(source, format: format) } catch {
                try out.fail(source, name: name, error)
                continue
            }
            let has = old.frames(fps: format.fps), shown = BlenderUse.frames(for: uses, recipe: old, fps: format.fps, handles: 0)
            if old.quality == "final" && (quality.name == "medium" || old.samples >= quality.samples) || old.quality == quality.name && quality.name == "medium",
               now == old.hash, has.lowerBound <= shown.lowerBound, has.upperBound >= shown.upperBound {
                out.skipped.append(source.id)
                continue
            }
            if now != old.hash { notes.append("\"\(name)\" was made from an older version of the model or of EditDay's look; check it again") }
            if quality.name == "final" {
                do throws(PipelineError) { try await compare(recipe, format: format, name: name, notes: &notes) } catch {
                    try out.fail(source, name: name, error)
                    continue
                }
            }
            items.append(Item(source: source, name: name, recipe: recipe, range: BlenderUse.frames(for: uses, recipe: recipe, fps: format.fps)))
        }
        let drafts = Set(project.sources.filter { $0.blender != nil }.map(\.path))
        let used = Set(project.cutaways.compactMap(\.asset) + project.cuts.compactMap { cut in project.sources.first { $0.id == cut.source }?.path })
        for path in used where ReverseClip.isReversed(path: path) {
            let sidecar = projectDir.appendingPathComponent(path + ".reversed.json")
            guard let from = try? TranscriptFiles.read(ReversedMedia.self, sidecar).original, from.hasPrefix(Self.folder + "/") else { continue }
            notes.append("a reversed copy of \(drafts.contains(from) ? from : "a Blender clip") keeps its old quality; play it forward, run again, then reverse it")
        }
        return (items, format)
    }

    static func isShown(_ source: Source, project: Project, content: SessionContent) -> Bool {
        project.cuts.contains { $0.source == source.id } || content.timeline.cutaways.contains { $0.asset == source.path }
    }

    static func title(of source: Source, in project: Project) -> String {
        project.cutaways.first { $0.asset == source.path }?.name ?? name(of: source)
    }

    /// What `source` would be called if it were rendered again now, the same way.
    private func currentHash(_ source: Source, format: EditDayCore.Format) async throws(PipelineError) -> String? {
        guard let recipe = source.blender else { return nil }
        let setup = try await setup(recipe, quality: try BlenderQuality.named(recipe.quality), format: format)
        return try hash(setup, recipe: recipe, frames: recipe.frames(fps: setup.fps))
    }

    /// Renders the first, middle and last frame at the real settings. They are kept, so the time is not lost.
    private func measure(_ item: Item, quality: BlenderQuality, format: EditDayCore.Format) async throws(PipelineError) -> Item {
        var item = item
        item.recipe.samples = quality.samples
        item.recipe.step = quality.step
        let setup = try await setup(item.recipe, quality: quality, format: format)
        var folder = workspace.frames.appendingPathComponent(try hash(setup, recipe: item.recipe, frames: item.range), isDirectory: true)
        // Finished frames of a stopped run are not rendered again, so they cannot be measured: measure beside them.
        let resuming = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0.hasSuffix(".png") }
        if resuming { folder = workspace.frames.appendingPathComponent("measure-\(UUID().uuidString)", isDirectory: true) }
        defer { if resuming { try? FileManager.default.removeItem(at: folder) } }
        item.measured = resuming ? nil : folder
        let gap = max(1, (item.frames - 1) / 2) * quality.step
        var job = setup.job
        job["frames"] = .string(folder.path)
        job["first"] = .int(Int64(item.range.lowerBound))
        job["last"] = .int(Int64(min(item.range.upperBound, item.range.lowerBound + 2 * gap + 1)))
        job["step"] = .int(Int64(gap))
        let began = ContinuousClock.now
        let result = try await workspace.run(.shot, blend: setup.copy.file, job: job)
        let times = (result["times"]?.arrayValue ?? []).compactMap(\.doubleValue), wall = Self.seconds(since: began)
        let later = times.dropFirst()
        item.frame = later.isEmpty ? (times.first ?? wall) : later.reduce(0, +) / Double(later.count)
        // Loading the file and warming up is paid once more by the real render.
        item.start = max(0, wall - Double(times.count) * item.frame)
        return item
    }

    // MARK: - One clip

    /// Renders one clip and swaps it in, as the project is by then. A clip that was made longer meanwhile is rendered once more.
    private func finish(_ item: Item, quality: BlenderQuality, format: EditDayCore.Format, notes: inout [String], progress: @escaping Progress)
        async throws(PipelineError) -> String {
        var range = item.range
        for attempt in 0..<2 {
            let (current, needed) = try await stillThere(item, format: format)
            if needed.lowerBound < range.lowerBound || needed.upperBound > range.upperBound {
                range = min(range.lowerBound, needed.lowerBound)..<max(range.upperBound, needed.upperBound)
            }
            var recipe = item.recipe
            recipe.samples = quality.samples
            recipe.step = quality.step
            let made = try await render(recipe, quality: quality, frames: range, format: format, name: Self.name(of: item.source), progress: progress)
            do throws(PipelineError) {
                let saved = try await AgentEdits(projectDir: projectDir).open().session.replaceBlenderShot(current, with: made.source)
                for note in made.notes where !notes.contains(note) { notes.append(note) }
                return "\(item.source.id) \"\(item.name)\": \(Format.number(made.source.duration, 2)) s in \(Self.minutes(made.seconds)) (v\(saved.version)): \(made.source.path)"
            } catch {
                let (_, now) = try await stillThere(item, format: format)
                guard attempt == 0, now.lowerBound < range.lowerBound || now.upperBound > range.upperBound else { throw error }
            }
        }
        throw .user("the clip kept changing while it was rendering; run again")
    }

    /// The source as it is now, and the frames its clips show, without spare.
    private func stillThere(_ item: Item, format: EditDayCore.Format) async throws(PipelineError) -> (Source, Range<Int>) {
        let opened = try await AgentEdits(projectDir: projectDir).open()
        guard let source = opened.project.sources.first(where: { $0.id == item.source.id }) else { throw .user("it was removed from the project") }
        guard let recipe = source.blender, recipe.isSameShot(as: item.recipe) else { throw .user("the shot was changed meanwhile; run again") }
        let uses = BlenderUse.all(of: source, project: opened.project, timeline: opened.content.timeline)
        // Taken off the timeline: the library still gets what was planned.
        return (source, uses.isEmpty ? item.range : BlenderUse.frames(for: uses, recipe: recipe, fps: format.fps, handles: 0))
    }

    static func minutes(_ seconds: Double) -> String {
        seconds < 90 ? "\(Int(seconds.rounded())) s" : "\(Format.number(seconds / 60, 1)) min"
    }
}
