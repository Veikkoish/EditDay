import Foundation

/// Brings the queue to the server: announces a file, sends the parts that are missing, asks for the check. Everything can be repeated, so
/// after a stop, a crash or a night without network it simply looks at what is missing again.
public actor InboxSender {
    /// Parts written out as files at one time, over all jobs: 32 of 8 MB.
    static let window = 32

    public nonisolated let queue: InboxQueue
    private let uploads: InboxUploads
    private var client: InboxClient?
    private var busy: Set<String> = []
    private var again: Set<String> = []
    private var changed: (@Sendable () -> Void)?

    public init(queue: InboxQueue, uploads: InboxUploads) { self.queue = queue; self.uploads = uploads }

    public func start(client: InboxClient?, configuration: URLSessionConfiguration, changed: (@Sendable () -> Void)? = nil) {
        self.client = client
        self.changed = changed
        uploads.start(configuration) { [weak self] part, problem in await self?.ended(part, problem) }
    }

    public func use(_ client: InboxClient?) { self.client = client }

    /// Chooses the project for jobs that wait for one, and starts.
    public func send(_ ids: [String], to project: InboxProject, wanted: Bool) async {
        for id in ids {
            guard var job = queue.load(id), job.state == .new else { continue }
            job.project = project; job.wanted = wanted; job.state = .sending; job.problem = nil
            keep(job)
        }
        await advance()
    }

    /// Everything that should be on its way, one job after the other.
    public func advance() async { await advance(except: nil) }

    private func advance(except failed: String?) async {
        for job in queue.jobs() where job.state == .sending && job.id != failed { await advance(job.id) }
    }

    public func cancel(_ id: String) async {
        await uploads.cancel(job: id)
        queue.remove(id)
        changed?()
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
        queue.remove(job.id)
        changed?()
        await advance()
    }

    private func advance(_ id: String) async {
        // One at a time for a job; what happens meanwhile is looked at once more.
        guard busy.insert(id).inserted else { again.insert(id); return }
        repeat {
            again.remove(id)
            await step(id)
        } while again.contains(id)
        busy.remove(id)
    }

    private func step(_ id: String) async {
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
                                  wanted: job.wanted ? project.id : nil), id: id)
            // Given up meanwhile.
            guard queue.load(id) != nil else { return }
            if progress.state == .ready { return finished(job) }
            guard progress.partSize > 0, progress.partSize <= 64 << 20 else { throw .badAnswer }
            let count = InboxFile.partCount(size: job.size, partSize: progress.partSize)
            job.parts = count
            job.done = Double(count - progress.missing.count) / Double(count)
            job.problem = nil
            keep(job)
            if progress.missing.isEmpty {
                guard try await client.finish(id).state == .ready else { throw .badAnswer }
                return finished(job)
            }
            let flying = await uploads.inFlight()
            for number in progress.missing.filter({ (0..<count).contains($0) && !flying.contains(.init(job: id, number: $0)) })
                .prefix(max(0, Self.window - flying.count)) {
                let data = try InboxFile.part(number, of: file, size: job.size, partSize: progress.partSize)
                let part = queue.part(id, number)
                do { try data.write(to: part) } catch { throw .file("There is no room on this device.") }
                uploads.send(try client.partRequest(id, number: number, data: data), file: part, as: .init(job: id, number: number))
            }
        } catch {
            guard var job = queue.load(id) else { return }
            if error == .wrongBytes, job.wrong < 3 {
                job.wrong += 1
                again.insert(id)
            } else if error != .cancelled { job.problem = error.message }
            keep(job)
        }
    }

    private func finished(_ job: InboxJob) {
        var job = job
        job.state = .sent; job.done = 1; job.problem = nil
        keep(job)
        queue.emptied(job)
    }

    private func ended(_ part: InboxUploads.Part, _ problem: InboxError?) async {
        try? FileManager.default.removeItem(at: queue.part(part.job, part.number))
        guard var job = queue.load(part.job), job.state == .sending, problem != .cancelled else { return }
        if let problem {
            job.problem = problem.message
            keep(job)
            // Wrong bytes are sent again; without a server or a place on it, trying on at once would only burn the battery.
            guard problem == .wrongBytes, job.wrong < 3 else {
                // Its place is free for the others.
                if await uploads.inFlight().isEmpty { await advance(except: part.job) }
                return
            }
            job.wrong += 1
            keep(job)
        } else if let parts = job.parts {
            job.done = min(0.99, job.done + 1 / Double(parts))
            keep(job)
        }
        // Not after every part: the question costs a round trip.
        let flying = await uploads.inFlight()
        if flying.filter({ $0.job == part.job }).count < 8 { await advance(part.job) }
        if flying.isEmpty { await advance() }
    }

    private func keep(_ job: InboxJob) {
        guard queue.load(job.id) != nil else { return }
        try? queue.save(job)
        changed?()
    }
}
