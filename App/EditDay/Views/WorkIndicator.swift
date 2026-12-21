import SwiftUI

/// What the app is busy with, in the top bar: name, bar and percent, or a spinner when it can't be counted.
/// More than one at a time shows the first and a count; hover lists them all.
struct WorkIndicator: View {
    let items: [WorkItem]
    var compact = false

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
            .help(items.map { [$0.title, $0.percent].compactMap(\.self).joined(separator: " ") }.joined(separator: "\n"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityValue(item.percent ?? "In progress")
            .uiTestID("work-indicator")
        }
    }
}
