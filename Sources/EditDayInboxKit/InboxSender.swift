import Foundation

/// Brings the queue to the server: announces files, sends the parts that are missing, asks for the check. Everything can be repeated, so
/// after a stop, a crash or a night without network it simply looks at what is missing again.
public actor InboxSender {
    /// Parts written out as files at one time, over all jobs. While the app sleeps iOS sends only what is there already, and wakes the app
    /// more and more rarely for the next ones, so it is as many as there is room for: 64 to 256 of 8 MB.
    static func window(free: Int64) -> Int { min(256, max(64, Int(free / 4 / (8 << 20)))) }
    private static let pauses: [Double] = [3, 10, 30, 60, 120, 300]

    public nonisolated let queue: InboxQueue
    private let uploads: InboxUploads
    private let pauses: [Double]
    private var client: InboxClient?
    private var busy: Set<String> = []
    private var again: Set<String> = []
    private var asleep = false
    /// Files the server refuses, for a full disk for example. They wait until the app has a look again (opened, or woken now and then) and do
    /// not try on by themselves, unless another part of theirs gets through: then there is progress, so it cannot go on for ever.
    private var refused: Set<String> = []
    private var changed: (@Sendable () -> Void)?
    /// Tries in a row that found no server.
    private var misses = 0
    private var retry: Task<Void, Never>?

    public init(queue: InboxQueue, uploads: InboxUploads, pauses: [Double]? = nil) {
        self.queue = queue; self.uploads = uploads; self.pauses = pauses ?? Self.pauses
    }

    deinit { retry?.cancel() }

    public func start(client: InboxClient?, configuration: URLSessionConfiguration, changed: (@Sendable () -> Void)? = nil) async {
        self.client = client
        self.changed = changed
        uploads.start(configuration) { [weak self] one, problem in await self?.ended(one, problem) }
        queue.tidy(except: await uploads.tries())
    }

    public func use(_ client: InboxClient?) { self.client = client }

    /// Whether the app is in front. Opening it means now: what iOS was given while the app slept is sent anew.
    public func sleeps(_ asleep: Bool) async {
        self.asleep = asleep
        if !asleep { await uploads.cancel { $0.late } }
    }

    /// Other rules or another server: parts on their way end, and what is missing is sent with `client`.
    public func restart(with client: InboxClient?) async {
        self.client = client
        for job in queue.jobs() where job.state == .sending { await uploads.cancel(job: job.id) }
        await advance()
    }

    /// Chooses the project for jobs that wait for one, and starts.
    public func send(_ ids: [String], to project: InboxProject, wanted: Bool) async {
        for id in ids {
            guard var job = queue.load(id), job.state == .new else { continue }
            job.project = project; job.wanted = wanted; job.state = .sending; job.problem = nil
            keep(job)
        }
        await advance()
    }

    /// Everything that should be on its way. All files are announced before the first one is sent, so the Mac knows what is coming.
    public func advance() async {
        refused = []
        await goOn()
    }

    private func goOn() async {
        let jobs = queue.jobs().filter { $0.state == .sending && !refused.contains($0.id) }
        for job in jobs where job.parts == nil { await advance(job.id, sending: false) }
        for job in jobs { await advance(job.id) }
    }

    public func cancel(_ id: String) async {
        await uploads.cancel(job: id)
        let job = queue.load(id)
        queue.remove(id)
        changed?()
        // Its room on the server is free again. If the server is off, it stays there until the owner removes it.
        if let client, let job, job.state == .sending, job.sha256 != nil { Task { try? await client.stop(id) } }
        await advance()
    }

    /// Back to choosing a project, for one that is gone from the Mac.
    public func chooseAgain(_ id: String) async {
        guard let job = queue.load(id), job.state == .sending else { return }
        await uploads.cancel(job: id)
        // Another id: the server has the first one under the other project.
        let old = queue.file(job)
        guard var fresh = try? queue.add(old, name: job.name, now: job.added) else { return }
        fresh.sha256 = job.sha256
        keep(fresh)
        try? FileManager.default.copyItem(at: queue.thumbnail(job), to: queue.thumbnail(fresh))
        await cancel(id)
    }

    /// Notes which files the Mac has. Lines it has had for a week go; the media is on the server and in Photos.
    public func arrived(_ ids: Set<String>, now: Date = Date()) {
        for var job in queue.jobs() where job.state == .sent {
            if job.arrived != true, ids.contains(job.id) {
                job.arrived = true
                keep(job)
            } else if job.arrived == true, now.timeIntervalSince(job.added) > 7 * 86400 {
                queue.remove(job.id)
                changed?()
            }
        }
    }

    private func advance(_ id: String, sending: Bool = true) async {
        // One at a time for a job; what happens meanwhile is looked at once more.
        guard busy.insert(id).inserted else { again.insert(id); return }
        repeat {
            again.remove(id)
            await step(id, sending: sending)
        } while again.contains(id)
        busy.remove(id)
    }

    private func step(_ id: String, sending: Bool) async {
        guard let client, var job = queue.load(id), job.state == .sending, let project = job.project else { return }
        do throws(InboxError) {
            let file = queue.file(job)
            let sha256: String
            if let known = job.sha256 { sha256 = known } else {
                sha256 = try await Task.detached { () -> Result<String, InboxError> in
                    do throws(InboxError) { return .success(try InboxFile.sha256(file)) } catch { return .failure(error) }
                }.value.get()
                job.sha256 = sha256
                keep(job)
            }
            if job.wanted { try await client.want(project) }
            let progress = try await client.announce(
                InboxAnnouncement(name: job.name, kind: job.kind, size: job.size, sha256: sha256, project: job.wanted ? nil : project.id,
                                  wanted: job.wanted ? project.id : nil, place: job.place), id: id)
            // Given up meanwhile.
            guard queue.load(id) != nil else { try? await client.stop(id); return }
            if progress.state == .ready { return finished(job) }
            guard progress.partSize > 0, progress.partSize <= 64 << 20 else { throw .badAnswer }
            let count = InboxFile.partCount(size: job.size, partSize: progress.partSize)
            job.parts = count
            job.done = min(0.99, Double(count - progress.missing.count) / Double(count))
            job.problem = nil
            keep(job)
            guard sending else { return }
            let flying = await moving()
            if progress.missing.isEmpty {
                guard !flying.contains(.init(job: id, number: InboxUploads.Part.finish)) else { return }
                let one = InboxUploads.Try(.init(job: id, number: InboxUploads.Part.finish), late: asleep), empty = queue.part(one)
                do { try Data("{}".utf8).write(to: empty) } catch { throw .file("There is no room on this device.") }
                return uploads.send(try client.finishRequest(id), file: empty, as: one)
            }
            let room = Self.window(free: Self.free(queue.folder)) - flying.count
            for number in progress.missing.filter({ (0..<count).contains($0) && !flying.contains(.init(job: id, number: $0)) }).prefix(max(0, room)) {
                let data = try InboxFile.part(number, of: file, size: job.size, partSize: progress.partSize)
                let one = InboxUploads.Try(.init(job: id, number: number), late: asleep), part = queue.part(one)
                do { try data.write(to: part) } catch { throw .file("There is no room on this device.") }
                uploads.send(try client.partRequest(id, number: number, data: data), file: part, as: one)
            }
        } catch {
            guard var job = queue.load(id) else { return }
            if error != .cancelled { job.problem = error.message }
            keep(job)
            if error.isPassing { await later(id) } else if error != .cancelled { refused.insert(id) }
        }
    }

    private static func free(_ folder: URL) -> Int64 {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// What is really on its way, without the knock that waits for its time.
    private func moving() async -> Set<InboxUploads.Part> { await uploads.inFlight().filter { $0.number != InboxUploads.Part.knock } }

    /// The server is off, or the phone is in a lift: tries again, more and more rarely.
    private func later(_ id: String) async {
        guard !pauses.isEmpty else { return }
        let pause = pauses[min(misses, pauses.count - 1)]
        await knock(id, after: max(60, pause))
        guard retry == nil else { return }
        misses += 1
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { return }
            await self?.tryAgain()
        }
    }

    /// The pause above sleeps with the app. This one iOS keeps: it asks the server at that time and wakes the app with the answer.
    private func knock(_ id: String, after pause: Double) async {
        guard uploads.worksAsleep, let client, await !uploads.inFlight().contains(where: { $0.number == InboxUploads.Part.knock }) else { return }
        let one = InboxUploads.Try(.init(job: id, number: InboxUploads.Part.knock)), empty = queue.part(one)
        guard let request = try? client.finishRequest(id), (try? Data("{}".utf8).write(to: empty)) != nil else { return }
        uploads.send(request, file: empty, as: one, after: pause)
    }

    func tryAgain() async {
        retry = nil
        await goOn()
    }

    private func finished(_ job: InboxJob) {
        var job = job
        misses = 0
        job.state = .sent; job.done = 1; job.problem = nil
        keep(job)
        queue.emptied(job)
    }

    private func ended(_ one: InboxUploads.Try, _ problem: InboxError?) async {
        try? FileManager.default.removeItem(at: queue.part(one))
        let part = one.part
        guard problem != .cancelled else { return }
        if part.number == InboxUploads.Part.knock {
            // Any answer of the server's own will do; what is missing is looked up anew.
            if let problem, problem.isPassing { return await later(part.job) }
            misses = 0
            return await goOn()
        }
        guard var job = queue.load(part.job), job.state == .sending else { return }
        if part.number == InboxUploads.Part.finish, problem == nil {
            finished(job)
            return await goOn()
        }
        if let problem {
            // Wrong bytes are sent again; a server that is away is looked for again later. Trying on at once would only burn the battery.
            if problem == .wrongBytes, job.wrong < 3 { job.wrong += 1 } else {
                job.problem = problem.message
                keep(job)
                if problem.isPassing { return await later(part.job) }
                refused.insert(part.job)
                // Its place is free for the others.
                if await moving().count < 8 { await goOn() }
                return
            }
        } else if let parts = job.parts {
            misses = 0
            refused.remove(part.job)
            job.done = min(0.99, job.done + 1 / Double(parts))
            job.problem = nil
        }
        keep(job)
        // Not after every part: the question costs a round trip.
        let own = await moving().count { $0.job == part.job }
        if own == 0 || problem != nil || own < 32 && own % 8 == 0 { await advance(part.job) }
        // Nothing left of this one to send: there is room for the next.
        if await moving().count < 8 { await goOn() }
    }

    private func keep(_ job: InboxJob) {
        guard queue.load(job.id) != nil else { return }
        try? queue.save(job)
        changed?()
    }
}
