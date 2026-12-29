import Foundation

/// What the server says is looked at before anything counts with it or shows it: a server that was taken over must not crash the Mac, or write
/// into its terminal.
enum InboxSound {
    static let mostEntries = 5000
    /// Dates between 1970 and 2100.
    static let dates = 0.0...4_102_444_800

    /// Without control characters, and without those that turn the direction of writing around.
    static func text(_ text: String, most: Int = 500) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.lazy.filter {
            switch $0.properties.generalCategory { case .control, .format, .lineSeparator, .paragraphSeparator: $0 == "\u{200D}"; default: true }
        }.prefix(most)))
    }

    static func date(_ value: Double?) -> Double? { value.flatMap { dates.contains($0) ? $0 : nil } }
}

extension InboxProject {
    var sound: InboxProject { InboxProject(id: id, title: InboxSound.text(title)) }
}

extension InboxProjects {
    var sound: InboxProjects {
        InboxProjects(projects: projects.prefix(InboxSound.mostEntries).map(\.sound),
                      wanted: wanted.prefix(InboxSound.mostEntries).filter { UUID(uuidString: $0.id) != nil }.map(\.sound))
    }
}

extension InboxWaiting {
    var sound: InboxWaiting {
        InboxWaiting(
            items: items.prefix(InboxSound.mostEntries).filter(\.isSound).map { item in
                var item = item
                item.name = InboxSound.text(item.name)
                item.wantedTitle = item.wantedTitle.map { InboxSound.text($0) }
                return item
            },
            // The numbers of files together stay far below what an Int holds; sizes are only added up as Double.
            coming: coming.prefix(InboxSound.mostEntries).filter { (1...100_000).contains($0.files) && (0...$0.files * InboxItem.mostBytes).contains($0.size) })
    }
}

extension InboxDevice {
    var sound: InboxDevice? {
        guard id.wholeMatch(of: /[0-9a-f]{16}/) != nil, ["phone", "mac"].contains(role) else { return nil }
        return InboxDevice(id: id, name: InboxSound.text(name, most: 100), role: role, added: InboxSound.date(added) ?? 0, seen: InboxSound.date(seen), you: you)
    }
}

extension InboxStatus {
    var sound: InboxStatus { InboxStatus(free: max(0, free), backup: InboxSound.date(backup)) }
}
