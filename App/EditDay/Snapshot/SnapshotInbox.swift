import EditDayPipeline
import SwiftUI

extension SnapshotKind {
    /// Made up here; no server is asked.
    @MainActor
    static func inbox(_ select: String?) -> AnyView {
        let entries = [
            InboxEntry(id: "1", name: "IMG_4591.MOV", kind: .video, size: 412_000_000, place: .project(title: "wireless-charging")),
            InboxEntry(id: "2", name: "A photo with quite a long name from the workbench in the evening.HEIC", kind: .photo, size: 3_200_000,
                       place: .new(title: "Mug warmer")),
            InboxEntry(id: "3", name: "IMG_4600.HEIC", kind: .photo, size: 2_900_000, place: .gone),
            InboxEntry(id: "4", name: "Memo.m4a", kind: .audio, size: 800_000, place: .project(title: "wireless-charging"),
                       problem: "The file did not arrive whole. Try again."),
        ]
        let model = switch select {
        case "connect": InboxModel(host: nil, problem: "The code is wrong or too old. Make a new one on the server.")
        case "empty": InboxModel(host: "box.tail1234.ts.net", notice: "Added IMG_4591.MOV to wireless-charging.")
        case "fetching": InboxModel(host: "box.tail1234.ts.net", entries: entries, fetching: ("IMG_4591.MOV", 0.42))
        default: InboxModel(host: "box.tail1234.ts.net", entries: entries)
        }
        return AnyView(InboxSheet(inbox: model, still: true).background(Surface.panel))
    }
}
