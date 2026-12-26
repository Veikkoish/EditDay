import EditDayPipeline
import Foundation
import Observation
import Synchronization

/// One heavy operation, as shown in the top bar. `fraction` nil = under way, but not countable.
struct WorkItem: Identifiable, Hashable {
    let id: String
    var title: String
    var fraction: Double?
    /// More for the tooltip: step, time left.
    var detail: String?
    /// Names the work in the cancel button or menu; nil when it cannot be cancelled there.
    var cancelTitle: String?

    var percent: String? { fraction?.formatted(.percent.precision(.fractionLength(0))) }
}

/// The heavy operations running now. Every one of them goes through here (or `ProjectModel.activeWork`), so they all
/// show up in the same place.
@MainActor @Observable
final class WorkTracker {
    private(set) var items: [WorkItem] = []
    @ObservationIgnored private var cancels: [String: () -> Void] = [:]

    /// Starts showing an operation; the returned id ends it. Pass `fraction: 0` when progress will follow.
    /// `cancel` puts a ✕ beside it.
    func begin(_ title: String, fraction: Double? = nil, cancel: (() -> Void)? = nil) -> String {
        let id = UUID().uuidString
        items.append(WorkItem(id: id, title: title, fraction: fraction, cancelTitle: cancel == nil ? nil : "Cancel “\(title)”"))
        cancels[id] = cancel
        return id
    }

    func end(_ id: String) {
        items.removeAll { $0.id == id }
        cancels[id] = nil
    }

    /// False when `id` is not work of this project.
    func cancel(_ id: String) -> Bool {
        guard let stop = cancels.removeValue(forKey: id) else { return false }
        stop()
        return true
    }

    /// A thread-safe progress sink for `id`. It passes on whole percents only, however often it is called.
    func reporter(_ id: String) -> @Sendable (Double) -> Void {
        let report = stepReporter(id)
        return { report(nil, $0) }
    }

    /// Like `reporter`, for work with several steps: a new title starts again from its own fraction.
    func stepReporter(_ id: String) -> @Sendable (String?, Double) -> Void {
        let last = Mutex((title: String?.none, percent: -1))
        return { [weak self] title, fraction in
            guard fraction.isFinite else { return }
            let percent = Int(min(1, max(0, fraction)) * 100)
            let news = last.withLock { last in
                guard title != last.title || percent > last.percent else { return false }
                last = (title, percent)
                return true
            }
            guard news else { return }
            Task { @MainActor in self?.update(id, title: title, percent: percent) }
        }
    }

    private func update(_ id: String, title: String?, percent: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let value = Double(percent) / 100
        if let title, title != items[i].title { items[i] = WorkItem(id: id, title: title, fraction: value, cancelTitle: items[i].cancelTitle) } else {
            // Updates hop to the main actor one by one and may land out of order.
            items[i].fraction = max(items[i].fraction ?? 0, value)
        }
    }
}

extension ProjectModel {
    /// Everything heavy going on in this project, exports and uploads first.
    var activeWork: [WorkItem] {
        var out: [WorkItem] = []
        if let renderProgress {
            // Graphics and cutouts are made before the first exported frame; show those while they run.
            let preparing = renderProgress == 0 && !renderCancelling && work.items.contains { $0.id == renderWork }
            if !preparing {
                out.append(WorkItem(id: "render", title: renderCancelling ? "Cancelling export" : "Exporting", fraction: renderProgress))
            }
        }
        return out + uploads + work.items
    }

    private var uploads: [WorkItem] { [youtubePublish.work, instagramPublish.work, tiktokPublish.work].compactMap(\.self) }

    var quitWarning: QuitWarning? {
        QuitWarning.make(voice: voice, exporting: renderProgress != nil && !renderCancelling, uploading: !uploads.isEmpty)
    }
}
