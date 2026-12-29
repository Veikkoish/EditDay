import EditDayCore
import EditDayInboxKit
import EditDayPipeline
import Foundation
import Observation

/// Media sent from the phone (ADR 0037). Looks quietly now and then while a server is connected, and puts what is there into its projects.
@MainActor @Observable
final class InboxModel {
    private static let automaticKey = "inboxAutomatic"

    private(set) var host: String?
    private(set) var entries: [InboxEntry] = []
    private(set) var coming: [InboxComing] = []
    private(set) var devices: [InboxDevice] = []
    private(set) var status: InboxStatus?
    private(set) var checking = false
    private(set) var connecting = false
    /// What is being downloaded, and how far.
    private(set) var fetching: (name: String, done: Double)?
    /// The last thing worth saying in the sheet.
    private(set) var notice: String?
    private(set) var problem: String?
    var show = false
    var connected: Bool { host != nil }
    /// Whether media is fetched without a click.
    var automatic: Bool {
        didSet {
            UserDefaults.standard.set(automatic, forKey: Self.automaticKey)
            if automatic { Task { await check(quiet: true) } }
        }
    }
    /// How many files are not in their project yet.
    var count: Int { entries.count + coming.reduce(0) { $0 + $1.files } }

    @ObservationIgnored private let inbox: Inbox
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var checked = ContinuousClock.now - .seconds(3600)
    @ObservationIgnored private var work: WorkTracker?
    @ObservationIgnored private var arrived: () async -> Void = {}

    init(paths: EditDayPaths) {
        inbox = Inbox(paths: paths)
        automatic = UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true
    }

    /// After the launch, so a server that is off never slows it down. `arrived`: projects were made or got media.
    func start(work: WorkTracker, arrived: @escaping () async -> Void) {
        self.work = work; self.arrived = arrived
        start()
    }

    private func start() {
        host = inbox.host
        guard looking == nil, connected else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check(quiet: true)
                // Sooner while something is on its way.
                try? await Task.sleep(for: .seconds(self?.coming.isEmpty == false ? 20 : 60))
            }
        }
    }

    /// The user came back to the app.
    func activated() { if connected, ContinuousClock.now - checked > .seconds(10) { Task { await check(quiet: true) } } }

    /// `quiet`: the user did not ask, so a server that is off is not worth a word.
    func check(quiet: Bool = false) async {
        guard connected, !checking, fetching == nil else { return }
        checking = true
        checked = .now
        do throws(PipelineError) {
            if automatic {
                // Projects asked for on the phone, before their media.
                let made = try await inbox.fetch(only: nil, again: false, downloads: false)
                if !made.made.isEmpty {
                    notice = "Made \(made.made.formatted()) from the phone."
                    await arrived()
                }
            }
            try await look()
            problem = nil
            try await inbox.publishProjects()
        } catch {
            if !quiet || error == .user(InboxError.notPaired.message) { problem = error.message }
        }
        checking = false
        if automatic, entries.contains(where: { $0.problem == nil && $0.place != .gone }) { fetch(asked: false) }
    }

    private func look() async throws(PipelineError) {
        let overview = try await inbox.overview()
        entries = overview.entries; coming = overview.coming
    }

    /// For the sheet only.
    func loadServer() async {
        guard connected else { return }
        do throws(PipelineError) {
            devices = try await inbox.devices()
            status = try await inbox.status()
        } catch { if problem == nil { problem = error.message } }
    }

    func revoke(_ device: InboxDevice) {
        Task {
            do throws(PipelineError) { try await inbox.revoke(device.id) } catch { problem = error.message }
            await loadServer()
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
                await loadServer()
            } catch { connecting = false; problem = error.message }
        }
    }

    func disconnect() {
        looking?.cancel(); looking = nil
        job?.cancel()
        Task {
            do throws(PipelineError) {
                let told = try await inbox.disconnect()
                host = nil; entries = []; coming = []; devices = []; status = nil; notice = nil
                problem = told ? nil : "Disconnected here, but the server could not be reached. Also remove this Mac there: editday-inbox revoke."
            } catch { problem = error.message }
        }
    }

    /// `item` nil: everything that has a place to go. `into`: another project than the phone chose. `asked` false: not by a click, so what
    /// did not work before is left alone.
    func fetch(_ item: InboxEntry? = nil, into: URL? = nil, asked: Bool = true) {
        guard fetching == nil else { return }
        let ids = item.map { [$0.id] } ?? entries.filter { $0.place != .gone && (asked || $0.problem == nil) }.map(\.id)
        guard !ids.isEmpty else { return }
        fetching = (entries.first { ids.contains($0.id) }?.name ?? "", 0)
        problem = nil; notice = nil
        let inbox = inbox, bar = work?.begin("Getting media from the phone", fraction: 0) { [weak self] in self?.stop() }
        let report = bar.flatMap { work?.reporter($0) }
        // Files differ in size, so the bar goes by bytes.
        let sizes = Dictionary(entries.filter { ids.contains($0.id) }.map { ($0.name, Double($0.size)) }) { $0 + $1 }
        let total = max(1, sizes.values.reduce(0, +))
        job = Task {
            do throws(PipelineError) {
                let out = try await inbox.fetch(only: Set(ids), into: into) { [weak self] name, done in
                    // Steps of a percent: a long video reports thousands of times.
                    Task { @MainActor in
                        guard let self, let now = self.fetching, now.name != name || done - now.done >= 0.01 || done == 1 else { return }
                        if now.name != name { self.before += sizes[now.name] ?? 0 }
                        self.fetching = (name, done)
                        report?(min(1, (self.before + done * (sizes[name] ?? 0)) / total))
                    }
                }
                if !out.added.isEmpty {
                    let places = Set(out.added.map(\.project))
                    let files = out.added.count == 1 ? out.added[0].name : "\(out.added.count) files"
                    notice = "Added \(files) to \(places.count == 1 ? places.first ?? "" : "\(places.count) projects")."
                    await arrived()
                }
                problem = out.problems.first
            } catch { problem = error == .user(InboxError.cancelled.message) || !asked && error == .user(InboxError.unreachable.message) ? nil : error.message }
            if let bar { work?.end(bar) }
            fetching = nil; job = nil; before = 0
            try? await look()
        }
    }

    /// Bytes of the files that are done in this round.
    @ObservationIgnored private var before = 0.0

    func stop() { job?.cancel() }

    /// For snapshots.
    init(host: String?, entries: [InboxEntry] = [], coming: [InboxComing] = [], devices: [InboxDevice] = [], status: InboxStatus? = nil,
         fetching: (name: String, done: Double)? = nil, notice: String? = nil, problem: String? = nil) {
        inbox = Inbox(paths: EditDayPaths())
        automatic = true
        self.host = host; self.entries = entries; self.coming = coming; self.devices = devices; self.status = status
        self.fetching = fetching; self.notice = notice; self.problem = problem
    }
}
