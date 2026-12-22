import EditDayCore
import Foundation
import Observation

/// Which work panels are open. One arrangement for the app, kept between launches and projects.
@MainActor @Observable
final class PanelsModel {
    static let shared = PanelsModel(key: "editorPanels")

    private(set) var arrangement: PanelArrangement
    @ObservationIgnored private let key: String?

    /// `key` nil keeps nothing (snapshots).
    init(key: String?, arrangement: PanelArrangement = PanelArrangement()) {
        self.key = key
        let saved = key.flatMap { UserDefaults.standard.data(forKey: $0) }
        self.arrangement = saved.flatMap { try? JSONDecoder().decode(PanelArrangement.self, from: $0) } ?? arrangement
    }

    func isOpen(_ panel: EditorPanel) -> Bool { arrangement.isOpen(panel) }
    func toggle(_ panel: EditorPanel) { change { $0.toggle(panel) } }
    func show(_ panel: EditorPanel, in slot: PanelArrangement.Slot? = nil) { change { $0.show(panel, in: slot) } }

    private func change(_ edit: (inout PanelArrangement) -> Void) {
        var next = arrangement
        edit(&next)
        guard next != arrangement else { return }
        arrangement = next
        if let key, let data = try? JSONEncoder().encode(next) { UserDefaults.standard.set(data, forKey: key) }
    }
}
