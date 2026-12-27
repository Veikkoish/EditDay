import EditDayCore
import EditDayPipeline
import SwiftUI

enum StatusTab: String, CaseIterable, Identifiable, Sendable {
    case activity = "Activity", usage = "Usage"
    var id: String { rawValue }
}

/// Activity feed and API usage, kept out of the inspector so it only ever shows the selection and the style.
struct StatusCenter: View {
    let model: ProjectModel
    @State private var tab = StatusTab.activity

    var body: some View {
        VStack(spacing: 0) {
            SegmentedBar(options: StatusTab.allCases, selection: $tab, label: { $0.rawValue }, horizontalPadding: 8)
                .padding(.vertical, 8)
            Divider()
            switch tab {
            case .activity: ActivityFeed(entries: model.activity) { model.revert(before: $0) }
            case .usage: UsagePanel(paths: model.paths)
            }
        }
    }

    /// Chrome around a non-scrolling body, for snapshots.
    static func snapshot<Body: View>(tab: StatusTab, @ViewBuilder body: () -> Body) -> some View {
        VStack(spacing: 0) {
            SegmentedBar(options: StatusTab.allCases, selection: .constant(tab), label: { $0.rawValue }, horizontalPadding: 8)
                .padding(.vertical, 8)
            Divider()
            body()
        }
    }
}

/// Header button: shows what the agent is doing right now, otherwise "Activity"; opens `StatusCenter` in a popover.
struct StatusChip: View {
    let model: ProjectModel
    var compact = false
    @State private var open = false
    @State private var agent: AgentActivity?

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                if let agent {
                    ProgressView().controlSize(.small)
                    if !compact {
                        Text("Agent: " + agent.tool.replacingOccurrences(of: "_", with: " ")).lineLimit(1).frame(maxWidth: 160)
                    }
                } else {
                    Image(systemName: "clock.arrow.circlepath")
                    if !compact { Text("Activity") }
                }
            }
            .font(.caption)
        }
        .help(agent == nil ? "Activity and usage" : "The agent is editing; open activity")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            StatusCenter(model: model).frame(width: 340, height: 520)
        }
        .task(id: model.directory) {
            while !Task.isCancelled {
                agent = AgentActivity.load(directory: model.directory)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .uiTestID("status-chip")
    }
}
