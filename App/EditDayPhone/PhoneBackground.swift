import BackgroundTasks
import EditDayInboxKit
import Network
import Observation
import UIKit
import UserNotifications

/// What keeps a transfer going while the phone is in the pocket. The files themselves are sent by iOS (InboxUploads); this gives the app time
/// to hand over the next ones. All of it may be refused by iOS, and then sending only takes longer.
@MainActor
final class PhoneBackground {
    static let refresh = (Bundle.main.bundleIdentifier ?? "") + ".refresh"
    private var task: BGContinuedProcessingTask?
    private var asked = false

    /// Right after the tap on Send, as iOS wants it: a transfer the owner can see and stop outside the app.
    func begin(_ title: String) {
        guard task == nil, !asked else { return }
        let id = (Bundle.main.bundleIdentifier ?? "") + ".send." + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { self?.began(task) }
        }
        guard registered else { return }
        asked = (try? BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: id, title: "Sending to \(title)", subtitle: "Getting ready"))) != nil
    }

    private func began(_ given: BGTask) {
        guard let given = given as? BGContinuedProcessingTask else { return given.setTaskCompleted(success: false) }
        given.progress.totalUnitCount = 1000
        given.expirationHandler = { [weak self] in Task { @MainActor in self?.end(false) } }
        task = given
        asked = false
    }

    func follow(_ groups: [InboxGroup]) {
        guard let task else { return }
        let open = groups.filter { $0.sent < $0.jobs.count }
        guard let first = open.first else { return end(true) }
        let done = open.reduce(0) { $0 + $1.done } / Double(open.count)
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(done * 1000))
        task.updateTitle("Sending to \(first.project.title)", subtitle: "\(first.sent) of \(first.jobs.count) on your server")
    }

    private func end(_ success: Bool) {
        task?.setTaskCompleted(success: success)
        task = nil
    }

    /// For a server that was off when the phone was put away.
    func lookLater() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refresh)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Half a minute or so more after the owner leaves the app, to finish copying out of Photos.
    func moreTime() -> MoreTime {
        let more = MoreTime()
        more.id = UIApplication.shared.beginBackgroundTask(withName: "Copying") { MainActor.assumeIsolated { more.end() } }
        return more
    }

    @MainActor final class MoreTime {
        fileprivate var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
            id = .invalid
        }
    }
}

/// Whether there is a network at all, so the app can say why it waits.
@MainActor @Observable
final class PhoneNetwork {
    private(set) var offline = false
    private(set) var mobile = false
    @ObservationIgnored private var monitor: NWPathMonitor?

    func start(_ back: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied, mobile = path.usesInterfaceType(.cellular)
            Task { @MainActor in
                guard let self else { return }
                let changed = self.offline && !offline || self.mobile && !mobile
                self.offline = offline; self.mobile = mobile
                if changed { back() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}

enum PhoneNotices {
    static func ask() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    static func tell(_ news: [InboxNews]) {
        for one in news {
            let content = UNMutableNotificationContent()
            content.title = one.title; content.body = one.body; content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: one.id, content: content, trigger: nil))
        }
    }
}
