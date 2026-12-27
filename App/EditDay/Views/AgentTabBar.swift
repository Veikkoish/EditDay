import EditDayCore
import SwiftUI

/// The open conversations, the earlier ones, and a new one.
struct AgentTabBar: View {
    @Bindable var agents: AgentTabs
    let still: Bool
    @State private var deleting: AgentModel?

    var body: some View {
        HStack(spacing: 4) {
            if still { tabs } else { ScrollView(.horizontal) { tabs }.scrollIndicators(.never) }
            Spacer(minLength: 0)
            if !still, !agents.history.isEmpty {
                Menu {
                    ForEach(agents.history) { chat in
                        Button("\(chat.title) (\(chat.changed.formatted(date: .abbreviated, time: .omitted)))") { agents.open(chat.id) }
                    }
                } label: { Image(systemName: "clock.arrow.circlepath") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Earlier conversations")
                    .accessibilityLabel("Earlier conversations")
            }
            IconButton("plus", help: "New conversation in its own tab") { agents.new() }.uiTestID("agent-new")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .confirmationDialog("Delete this conversation?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { tab in
            Button("Delete", role: .destructive) { agents.delete(tab) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("It cannot be brought back. The project keeps every edit.") }
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(agents.tabs) { tab in
                AgentTab(tab: tab, selected: tab === agents.current) { agents.select(tab) } close: { agents.close(tab) }
                    .contextMenu {
                        Button("Close Tab") { agents.close(tab) }.disabled(tab.working)
                        Button("Delete Conversation…", role: .destructive) { deleting = tab }.disabled(tab.working || tab.log.entries.isEmpty)
                    }
            }
        }
    }
}

private struct AgentTab: View {
    let tab: AgentModel
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: select) {
                HStack(spacing: 4) {
                    if tab.working {
                        Image(systemName: tab.asking ? "questionmark.circle.fill" : "circle.dotted").foregroundStyle(tab.asking ? .orange : .secondary)
                    }
                    Text(tab.log.title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 112, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tab.log.title)
            .accessibilityValue(tab.asking ? "Asks something" : tab.working ? "Working" : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 16, height: 16).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(selected || hovering ? 1 : 0).disabled(tab.working)
                .help("Close the tab. The conversation stays under Earlier conversations.")
                .accessibilityLabel("Close \(tab.log.title)")
        }
        .font(.caption)
        .foregroundStyle(selected ? .primary : .secondary)
        .padding(.leading, 8).padding(.trailing, 4).frame(height: 24)
        .background(Color.primary.opacity(selected ? 0.12 : hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
    }
}

/// How long an answer took, its tokens and price.
struct UsageLabel: View {
    let usage: AgentUsage
    /// The sum of a conversation.
    var whole = false

    var body: some View {
        Text([whole ? nil : time, "\(tokens) tokens", price].compactMap(\.self).joined(separator: " · "))
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            .help("""
                \(whole ? "This conversation" : "This answer"): \(usage.input.formatted()) tokens read, \(usage.output.formatted()) written, \
                \(usage.cacheRead.formatted()) from the cache, \(usage.cacheWrite.formatted()) added to it.
                The price is Claude Code's estimate at API prices. A Claude subscription is not billed for it.
                """)
    }

    private var tokens: String { usage.tokens.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) }
    private var time: String {
        Duration.seconds(usage.seconds.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
    }
    private var price: String {
        usage.dollars > 0 && usage.dollars < 0.01 ? "< $0.01" : "≈ " + usage.dollars.formatted(.currency(code: "USD").presentation(.narrow))
    }
}
