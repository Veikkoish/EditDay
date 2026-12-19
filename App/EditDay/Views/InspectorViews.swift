import EditDayCore
import EditDayPipeline
import SwiftUI

/// Activity feed, newest first, with "revert to before this" per entry.
struct ActivityFeed: View {
    let entries: [ProjectStore.Activity]
    var scrollable = true
    var onRevert: (ProjectStore.Activity) -> Void = { _ in }

    var body: some View {
        if entries.isEmpty {
            EmptyHint(text: "No activity yet.")
        } else if scrollable {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) { rows }.padding(10)
            }
        } else {
            Color.clear
                .overlay(alignment: .top) { VStack(alignment: .leading, spacing: 8) { rows }.padding(10) }
                .clipped()
        }
    }

    private var rows: some View {
        ForEach(Array(entries.enumerated().reversed()), id: \.offset) { _, entry in
            ActivityRow(entry: entry) { onRevert(entry) }
        }
    }
}

struct ActivityRow: View {
    let entry: ProjectStore.Activity
    let revert: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(entry.command)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                Text("v\(entry.version)").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text(time).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(entry.summary).font(.system(size: 12)).lineLimit(3)
            if entry.version > 0 {
                Button(action: revert) {
                    Label("Revert to before this", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var time: String {
        guard let date = try? Date(entry.time, strategy: .iso8601) else { return entry.time }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Month totals by service.
struct UsagePanel: View {
    let paths: EditDayPaths
    /// Preloaded report for snapshots; nil loads on appear.
    var preloaded: UsageReportSummary?
    @State private var report: UsageReportSummary?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report = preloaded ?? report {
                HStack {
                    Text("Usage \(report.month)").font(.headline)
                    Spacer()
                    if preloaded == nil {
                        Button {
                            Task { await load() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.plain)
                        .help("Refresh")
                    }
                }
                if report.services.isEmpty {
                    Text("No usage recorded this month.").foregroundStyle(.secondary)
                }
                ForEach(report.services, id: \.service) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(line.service).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text(money(line.estUSD)).font(.system(size: 12).monospacedDigit())
                        }
                        Text("\(line.calls) call\(line.calls == 1 ? "" : "s") · \(line.units.formatted(.number.precision(.fractionLength(0...2)))) \(line.unit)\(line.units == 1 ? "" : "s")")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
                Divider()
                HStack {
                    Text("Total (estimated)").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(money(report.totalUSD)).font(.system(size: 14, weight: .semibold).monospacedDigit())
                }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                Text("Loading usage…").foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { if preloaded == nil { await load() } }
    }

    private func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))
    }

    private func load() async {
        let paths = paths
        let result: Result<UsageReportSummary, PipelineError> = await Task.detached {
            Result { () throws(PipelineError) in try UsageReport(paths: paths).run() }
        }.value
        switch result {
        case .success(let value): report = value; error = nil
        case .failure(let e): error = e.message
        }
    }
}

struct InspectorView: View {
    @Bindable var model: ProjectModel

    var body: some View {
        VStack(spacing: 0) {
            SegmentedBar(options: InspectorTab.allCases, selection: $model.inspectorTab, label: { $0.rawValue }, horizontalPadding: 8)
                .padding(.vertical, 8)
            Divider()
            switch model.inspectorTab {
            case .selection: SelectionInspector(model: model)
            case .style: StyleInspector(model: model)
            case .activity:
                VStack(spacing: 0) {
                    AgentActivityBadge(directory: model.directory)
                    ActivityFeed(entries: model.activity) { model.revert(before: $0) }
                }
            case .usage: UsagePanel(paths: model.paths)
            }
        }
    }
}


private struct AgentActivityBadge: View {
    let directory: URL
    @State private var activity: AgentActivity?
    var body: some View {
        Group {
            if let activity {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Agent: " + activity.tool.replacingOccurrences(of: "_", with: " "))
                        .font(.caption).lineLimit(1)
                    Spacer()
                }
                .padding(10)
                Divider()
            }
        }
        .task(id: directory) {
            while !Task.isCancelled {
                activity = AgentActivity.load(directory: directory)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
