import SwiftUI

/// What the app is busy with, in the top bar: name, bar and percent, or a spinner when it can't be counted.
/// More than one at a time shows the first and a count; hover lists them all.
struct WorkIndicator: View {
    let items: [WorkItem]
    var compact = false
    var cancel: (WorkItem) -> Void = { _ in }

    var body: some View {
        if let item = items.first {
            HStack(spacing: 8) {
                if !compact || item.fraction == nil {
                    Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 170)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let fraction = item.fraction {
                    ProgressView(value: fraction).frame(width: compact ? 70 : 110)
                    Text(item.percent ?? "").font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
                } else {
                    ProgressView().controlSize(.small)
                }
                if items.count > 1 {
                    Text(verbatim: "+\(items.count - 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
            }
            .help(items.map(Self.line).joined(separator: "\n"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityValue([item.percent ?? "In progress", item.detail, items.count > 1 ? "\(items.count - 1) more" : nil]
                .compactMap(\.self).joined(separator: ", "))
            .uiTestID("work-indicator")
            stop
        }
    }

    /// A plain ✕ only for the one item on show. With several, it could be taken for another one's, so a menu names them.
    @ViewBuilder private var stop: some View {
        let stoppable = items.filter { $0.cancelTitle != nil }
        if items.count == 1, let item = stoppable.first, let title = item.cancelTitle {
            ToolbarButton("xmark", help: title) { cancel(item) }.uiTestID("work-cancel")
        } else if !stoppable.isEmpty {
            Menu {
                ForEach(stoppable) { item in Button(item.cancelTitle ?? "") { cancel(item) } }
            } label: {
                Image(systemName: "xmark")
                    .frame(width: ToolbarButton<Image>.hitSize.width, height: ToolbarButton<Image>.hitSize.height).contentShape(Rectangle())
            }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Cancel a render…").accessibilityLabel("Cancel a render").uiTestID("work-cancel")
        }
    }

    private static func line(_ item: WorkItem) -> String {
        [[item.title, item.percent].compactMap(\.self).joined(separator: " "), item.detail].compactMap(\.self).joined(separator: "\n")
    }
}
