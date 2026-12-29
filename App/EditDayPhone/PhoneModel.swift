import EditDayInboxKit
import Foundation
import Observation
import UIKit

/// The whole app: what was picked, where it goes, how far it is.
@MainActor @Observable
final class PhoneModel {
    static let shared = PhoneModel()
    /// The folder shared with the share sheet; its name follows the signature (Phone.xcconfig).
    static let group = Bundle.main.object(forInfoDictionaryKey: "EditDayGroup") as? String ?? ""
    static let mobileDataKey = "mobileData", projectsKey = "projects", copyingKey = "copying"

    private(set) var host: String?
    private(set) var jobs: [InboxJob] = []
    private(set) var projects = InboxProjects()
    private(set) var status: InboxStatus?
    private(set) var connecting = false
    /// Files being copied out of Photos.
    private(set) var copying = 0
    /// Goes up when thumbnails were made later than their rows.
    private(set) var pictures = 0
    /// About the server.
    private(set) var problem: InboxError?
    /// About something done here; stays until it is put away.
    var notice: String?
    let network = PhoneNetwork()
    var mobileData: Bool {
        didSet {
            UserDefaults.standard.set(mobileData, forKey: Self.mobileDataKey)
            use(PhoneAccount.load())
            let client = client, sender = sender
            Task { await sender.restart(with: client) }
        }
    }

    @ObservationIgnored private let queue: InboxQueue
    @ObservationIgnored private let uploads = InboxUploads()
    @ObservationIgnored private let sender: InboxSender
    @ObservationIgnored private let background = PhoneBackground()
    @ObservationIgnored private var client: InboxClient?
    @ObservationIgnored private var started = false
    /// Where the files still being copied go, once it is chosen.
    @ObservationIgnored private var choice: (project: InboxProject, wanted: Bool)?

    var connected: Bool { host != nil }
    var new: [InboxJob] { jobs.filter { $0.state == .new } }
    var groups: [InboxGroup] { InboxGroup.groups(jobs) }
    /// The server shut this phone out, or was set up anew. What waits here is kept for the next pairing.
    var shutOut: Bool { problem == .notPaired || jobs.contains { $0.state == .sending && $0.problem == InboxError.notPaired.message } }

    init(folder: URL? = nil) {
        let home = folder ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group) ?? URL.applicationSupportDirectory
        queue = InboxQueue(folder: home.appendingPathComponent("queue", isDirectory: true))
        sender = InboxSender(queue: queue, uploads: uploads)
        mobileData = UserDefaults.standard.object(forKey: Self.mobileDataKey) as? Bool ?? true
    }

    func start() {
        guard !started else { return }
        started = true
        use(PhoneAccount.load())
        jobs = queue.jobs()
        if let data = UserDefaults.standard.data(forKey: Self.projectsKey), let known = try? JSONDecoder().decode(InboxProjects.self, from: data) { projects = known }
        let lost = UserDefaults.standard.integer(forKey: Self.copyingKey)
        if lost > 0 { notice = "\(lost == 1 ? "1 file was" : "\(lost) files were") not copied before EditDay was closed. Pick what is missing below again." }
        UserDefaults.standard.set(0, forKey: Self.copyingKey)
        network.start { [weak self] in self?.refresh() }
        let configuration = URLSessionConfiguration.background(withIdentifier: "com.fridaybuilds.EditDayPhone.uploads")
        configuration.sessionSendsLaunchEvents = true
        let client = client, sender = sender
        Task {
            await sender.start(client: client, configuration: configuration) { Task { @MainActor in PhoneModel.shared.reload() } }
            await sender.sleeps(UIApplication.shared.applicationState == .background)
            refresh()
        }
    }

    private func use(_ account: PhoneAccount?) {
        client = account.map { InboxClient(address: $0.address, token: $0.token, cellular: mobileData) }
        host = account?.address.host()
    }

    /// The system waits for `done` before it lets the app sleep again.
    func woken(_ done: @escaping () -> Void) {
        start()
        let finish = UncheckedDone(call: done)
        uploads.whenQuiet { Task { @MainActor in finish.call() } }
    }

    private struct UncheckedDone: @unchecked Sendable { let call: () -> Void }

    private func reload() {
        let before = jobs
        jobs = queue.jobs()
        guard started else { return }
        background.follow(groups)
        if UIApplication.shared.applicationState != .active { PhoneNotices.tell(InboxNews.between(before, jobs)) }
    }

    /// Looks for what the share sheet added, and goes on with what is left.
    func refresh() {
        guard started else { return }
        reload()
        makeThumbnails()
        guard client != nil else { return }
        let sender = sender
        Task { await look() }
        Task { await sender.advance() }
    }

    /// Asks the server for what can change there: the Mac's projects, and what the Mac has taken.
    func look() async {
        guard started, let client else { return }
        do throws(InboxError) {
            projects = try await client.projects()
            UserDefaults.standard.set(try? JSONEncoder().encode(projects), forKey: Self.projectsKey)
            if jobs.contains(where: { $0.state == .sent }) { await sender.arrived(try await client.arrived()) }
            problem = nil
        } catch { if error != .cancelled { problem = error } }
        reload()
    }

    /// iOS lets the app have a look now and then while it sleeps.
    func wokenToLook() async {
        start()
        await look()
        await sender.advance()
    }

    /// The app came to the front.
    func opened() {
        let sender = sender
        Task { await sender.sleeps(false); refresh() }
    }

    func slept() {
        let sender = sender
        Task { await sender.sleeps(true) }
        if jobs.contains(where: { $0.state == .sending }) { background.lookLater() }
    }

    // MARK: - The server

    func connect(_ address: URL, code: String, name: String) {
        guard !connecting else { return }
        connecting = true; problem = nil
        Task {
            defer { connecting = false }
            do throws(InboxError) {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let pairing = try await InboxClient(address: address, token: nil).pair(code: code, name: name.isEmpty ? "iPhone" : String(name.prefix(60)))
                let account = PhoneAccount(address: address, token: pairing.token)
                guard pairing.role == "phone" else {
                    // Its key is of no use here and should not lie around.
                    try? await InboxClient(address: address, token: pairing.token).leave()
                    throw .file("This code was made for a Mac. Make one with “pair phone”.")
                }
                try account.save()
                use(account)
                await sender.restart(with: client)
                refresh()
            } catch { problem = error }
        }
    }

    func loadStatus() async { if let client { status = try? await client.status() } }

    func disconnect() {
        let client = client, sender = sender
        PhoneAccount.delete()
        use(nil)
        projects = InboxProjects(); status = nil; problem = nil
        UserDefaults.standard.removeObject(forKey: Self.projectsKey)
        Task {
            await sender.restart(with: nil)
            do throws(InboxError) { try await client?.leave() } catch {
                guard error != .notPaired else { return }
                notice = "Disconnected here, but the server could not be reached. Remove this phone there too: in EditDay on the Mac, or with “editday-inbox revoke”."
            }
        }
    }

    // MARK: - Media

    /// Copies what was picked, in that order. The project can be chosen meanwhile.
    func add(_ picked: [PickedItem]) {
        if copying == 0 { choice = nil }
        count(picked.count)
        notice = nil
        let queue = queue, start = Date(), time = background.moreTime()
        Task {
            for (i, item) in picked.enumerated() {
                do {
                    let media = try await item.load()
                    let job = try await Task.detached {
                        defer { try? FileManager.default.removeItem(at: media.file.deletingLastPathComponent()) }
                        let job = try queue.add(media.file, now: start.addingTimeInterval(Double(i) / 1000), hashing: true)
                        await PhoneThumbnail.make(for: job, in: queue)
                        return job
                    }.value
                    if let choice { await sender.send([job.id], to: choice.project, wanted: choice.wanted) }
                } catch { notice = (error as? InboxError)?.message ?? "A file could not be read from Photos." }
                count(-1)
                reload()
            }
            time.end()
        }
    }

    private func count(_ change: Int) {
        copying += change
        UserDefaults.standard.set(copying, forKey: Self.copyingKey)
    }

    func send(to project: InboxProject, wanted: Bool) {
        let ids = new.map(\.id), sender = sender
        if copying > 0 { choice = (project, wanted) }
        if wanted, !projects.wanted.contains(project) { projects.wanted.append(project) }
        PhoneNotices.ask()
        background.begin(project.title)
        Task { await sender.send(ids, to: project, wanted: wanted) }
    }

    func remove(_ job: InboxJob) { let sender = sender; Task { await sender.cancel(job.id); reload() } }
    /// Only the lines; the originals stay in Photos and the media on the server.
    func clearSent() { for job in jobs where job.state == .sent { queue.remove(job.id) }; reload() }
    func chooseAgain(_ group: InboxGroup) {
        let sender = sender, ids = group.jobs.filter { $0.state == .sending && $0.problem == InboxError.unknownProject.message }.map(\.id)
        Task { for id in ids { await sender.chooseAgain(id) } }
    }
    /// For something the owner has put right, such as a full disk.
    func tryAgain() { refresh() }

    func thumbnail(_ job: InboxJob) -> URL { queue.thumbnail(job) }

    /// The share sheet has too little memory to make them.
    private func makeThumbnails() {
        let queue = queue, without = new.filter { !FileManager.default.fileExists(atPath: queue.thumbnail($0).path) }
        guard !without.isEmpty, copying == 0 else { return }
        Task {
            await Task.detached { for job in without { await PhoneThumbnail.make(for: job, in: queue) } }.value
            pictures += 1
        }
    }

    #if DEBUG
    func addFile(_ file: URL) { do throws(InboxError) { try queue.add(file, hashing: true) } catch { notice = error.message }; reload() }

    /// Pictures of the screens; no server and no Keychain.
    func show(host: String?, jobs: [InboxJob], projects: InboxProjects, problem: InboxError? = nil, notice: String? = nil, copying: Int = 0, status: InboxStatus? = nil) {
        started = false  // nothing real is looked at
        self.host = host; self.jobs = jobs; self.projects = projects; self.problem = problem; self.notice = notice; self.copying = copying; self.status = status
    }
    #endif
}
