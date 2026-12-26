import EditDayCore
import EditDayInboxKit
import EditDayPipeline
import Foundation
import Observation

/// Media sent from the phone (ADR 0037). Looks quietly now and then while a server is connected; nothing is downloaded by itself.
@MainActor @Observable
final class InboxModel {
    static let pause = Duration.seconds(300)

    private(set) var host: String?
    private(set) var entries: [InboxEntry] = []
    private(set) var checking = false
    private(set) var connecting = false
    /// What is being downloaded, and how far.
    private(set) var fetching: (name: String, done: Double)?
    /// The last thing worth saying in the sheet.
    private(set) var notice: String?
    private(set) var problem: String?
    var show = false
    var connected: Bool { host != nil }

    @ObservationIgnored private let inbox: Inbox
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?

    init(paths: EditDayPaths) { inbox = Inbox(paths: paths) }

    /// After the launch, so a server that is off never slows it down.
    func start() {
        host = inbox.host
        guard looking == nil, connected else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check(quiet: true)
                try? await Task.sleep(for: Self.pause)
            }
        }
    }

    /// `quiet`: the user did not ask, so a server that is off is not worth a word.
    func check(quiet: Bool = false) async {
        guard connected, !checking, fetching == nil else { return }
        checking = true
        defer { checking = false }
        do throws(PipelineError) {
            entries = try await inbox.waiting()
            problem = nil
            try await inbox.publishProjects()
        } catch {
            if !quiet || error == .user(InboxError.notPaired.message) { problem = error.message }
        }
    }

    func connect(address: String, code: String) {
        guard !connecting else { return }
        connecting = true; problem = nil
        Task {
            do throws(PipelineError) {
                try await inbox.connect(address: address, code: code)
                connecting = false
                start()
            } catch { connecting = false; problem = error.message }
        }
    }

    func disconnect() {
        looking?.cancel(); looking = nil
        job?.cancel()
        do throws(PipelineError) { try inbox.disconnect(); host = nil; entries = []; problem = nil; notice = nil } catch { problem = error.message }
    }

    /// `item` nil: everything that has a place to go. `into`: another project than the phone chose.
    func fetch(_ item: InboxEntry? = nil, into: URL? = nil) {
        guard fetching == nil else { return }
        let ids = item.map { [$0.id] } ?? entries.filter { $0.place != .gone }.map(\.id)
        guard !ids.isEmpty else { return }
        fetching = (entries.first { ids.contains($0.id) }?.name ?? "", 0)
        problem = nil; notice = nil
        let inbox = inbox
        job = Task {
            do throws(PipelineError) {
                let out = try await inbox.fetch(only: Set(ids), into: into) { [weak self] name, done in
                    // Steps of a percent: a long video reports thousands of times.
                    Task { @MainActor in
                        guard let self, let now = self.fetching, now.name != name || done - now.done >= 0.01 || done == 1 else { return }
                        self.fetching = (name, done)
                    }
                }
                if !out.added.isEmpty {
                    let places = Set(out.added.map(\.project))
                    let files = out.added.count == 1 ? out.added[0].name : "\(out.added.count) files"
                    notice = "Added \(files) to \(places.count == 1 ? places.first ?? "" : "\(places.count) projects")."
                }
                problem = out.problems.first
            } catch { problem = error == .user(InboxError.cancelled.message) ? nil : error.message }
            fetching = nil; job = nil
            let said = problem
            await check(quiet: true)
            problem = problem ?? said
        }
    }

    func stop() { job?.cancel() }

    /// For snapshots.
    init(host: String?, entries: [InboxEntry] = [], fetching: (name: String, done: Double)? = nil, notice: String? = nil, problem: String? = nil) {
        inbox = Inbox(paths: EditDayPaths())
        self.host = host; self.entries = entries; self.fetching = fetching; self.notice = notice; self.problem = problem
    }
}
