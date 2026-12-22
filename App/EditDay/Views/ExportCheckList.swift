import EditDayCore
import EditDayPipeline
import SwiftUI

/// What to look at before exporting. Nothing here blocks the export.
struct ExportCheckList: View {
    /// nil while checking.
    let issues: [ExportIssue]?
    var disabled = false
    let show: (Double) -> Void
    private static let limit = 5

    var body: some View {
        if let issues, !issues.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(issues.prefix(Self.limit).enumerated()), id: \.offset) { _, issue in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(issue.message, systemImage: issue.kind == .license ? "info.circle" : "exclamationmark.triangle")
                            .foregroundStyle(issue.kind == .license ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if let time = issue.time {
                            Button("Show") { show(time) }
                                .buttonStyle(.link)
                                .disabled(disabled)
                                .accessibilityLabel("Show in preview: \(issue.message)")
                        }
                    }
                }
                if issues.count > Self.limit {
                    Text("and \(issues.count - Self.limit) more").foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
    }
}
