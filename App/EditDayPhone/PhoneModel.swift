import EditDayInboxKit
import Foundation
import Observation
import PhotosUI
import SwiftUI
import UIKit

/// The whole app: what was shared, where it goes, how far it is.
@MainActor @Observable
final class PhoneModel {
    static let shared = PhoneModel()
    static let group = "group.com.fridaybuilds.EditDayPhone"

    private(set) var host: String?
    private(set) var jobs: [InboxJob] = []
    private(set) var projects = InboxProjects()
    private(set) var connecting = false
    /// Photos being copied out of the library.
    private(set) var copying = 0
    private(set) var problem: String?

    @ObservationIgnored private let queue: InboxQueue
    @ObservationIgnored private let uploads = InboxUploads()
    @ObservationIgnored private let sender: InboxSender
    @ObservationIgnored private var client: InboxClient?
    @ObservationIgnored private var started = false

    var connected: Bool { host != nil }
    var new: [InboxJob] { jobs.filter { $0.state == .new } }
    var sending: [InboxJob] { jobs.filter { $0.state == .sending } }
    var sent: [InboxJob] { jobs.filter { $0.state == .sent }.reversed() }

    init(folder: URL? = nil) {
        let home = folder ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group) ?? URL.applicationSupportDirectory
        queue = InboxQueue(folder: home.appendingPathComponent("queue", isDirectory: true))
        sender = InboxSender(queue: queue, uploads: uploads)
    }

    func start() {
        guard !started else { return }
        started = true
        use(PhoneAccount.load())
        jobs = queue.jobs()
        let configuration = URLSessionConfiguration.background(withIdentifier: "com.fridaybuilds.EditDayPhone.uploads")
        configuration.sessionSendsLaunchEvents = true
        let client = client, sender = sender
        Task {
            await sender.start(client: client, configuration: configuration) { Task { @MainActor in PhoneModel.shared.reload() } }
            refresh()
        }
    }

    private func use(_ account: PhoneAccount?) {
        client = account.map { InboxClient(address: $0.address, token: $0.token) }
        host = account?.address.host()
    }

    /// The system waits for `done` before it lets the app sleep again.
    func woken(_ done: @escaping () -> Void) {
        start()
        let finish = UncheckedDone(call: done)
        uploads.whenQuiet { Task { @MainActor in finish.call() } }
    }

    private struct UncheckedDone: @unchecked Sendable { let call: () -> Void }

    private func reload() { jobs = queue.jobs() }

    /// Looks for what the share sheet added, and goes on with what is left.
    func refresh() {
        guard started else { return }
        reload()
        guard let client else { return }
        Task {
            do throws(InboxError) { projects = try await client.projects(); problem = nil } catch { problem = error.message }
        }
        Task { await sender.advance() }
    }

    // MARK: - The server

    func connect(address: String, code: String) {
        guard !connecting else { return }
        connecting = true; problem = nil
        Task {
            defer { connecting = false }
            do throws(InboxError) {
                let url = try InboxAddress.parse(address)
                let pairing = try await InboxClient(address: url, token: nil).pair(code: code, name: UIDevice.current.name)
                guard pairing.role == "phone" else { throw .file("This code was made for a Mac. Make one with “pair phone”.") }
                let account = PhoneAccount(address: url, token: pairing.token)
                try account.save()
                use(account)
                await sender.use(client)
                refresh()
            } catch { problem = error.message }
        }
    }

    func disconnect() {
        PhoneAccount.delete()
        use(nil)
        projects = InboxProjects()
        Task { await sender.use(nil) }
    }

    // MARK: - Media

    func add(_ picked: [PhotosPickerItem]) {
        copying += picked.count
        Task {
            for item in picked {
                do {
                    guard let media = try await item.loadTransferable(type: PickedMedia.self) else { throw InboxError.file("A photo could not be read.") }
                    defer { try? FileManager.default.removeItem(at: media.file.deletingLastPathComponent()) }
                    let queue = queue, file = media.file
                    try await Task.detached { _ = try queue.add(file) }.value
                } catch { problem = (error as? InboxError)?.message ?? "A photo could not be read." }
                copying -= 1
                reload()
            }
        }
    }

    func send(to project: InboxProject, wanted: Bool) {
        let ids = new.map(\.id), sender = sender
        if wanted, !projects.wanted.contains(project) { projects.wanted.append(project) }
        Task { await sender.send(ids, to: project, wanted: wanted) }
    }

    func remove(_ job: InboxJob) { let sender = sender; Task { await sender.cancel(job.id); reload() } }
    /// Only the lines; the originals stay in Photos and the media on the server.
    func clearSent() { for job in sent { queue.remove(job.id) }; reload() }
    func chooseAgain(_ job: InboxJob) { let sender = sender; Task { await sender.chooseAgain(job.id) } }

    #if DEBUG
    func addFile(_ file: URL) { do throws(InboxError) { try queue.add(file) } catch { problem = error.message }; reload() }

    /// Pictures of the screens; no server and no Keychain.
    func show(host: String?, jobs: [InboxJob], projects: InboxProjects, problem: String? = nil) {
        started = false  // nothing real is looked at
        self.host = host; self.jobs = jobs; self.projects = projects; self.problem = problem
    }
    #endif
}

/// The original from the library, not a converted copy.
struct PickedMedia: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }

    /// The file is gone when this returns, so it is copied first.
    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedMedia {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: file)
        return PickedMedia(file: file)
    }
}
