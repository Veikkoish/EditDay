import EditDayCore
import EditDayPipeline
import SwiftUI

/// The chat with the agent: tabs of conversations, what it is doing, and what it asks.
struct AgentPanel: View {
    let project: ProjectModel
    @Bindable var agents: AgentTabs
    var still = false

    var body: some View {
        VStack(spacing: 0) {
            AgentTabBar(agents: agents, still: still)
            Divider()
            // A tab of its own keeps its scroll position and what is being written.
            AgentConversation(project: project, agent: agents.current, still: still).id(agents.current.id)
        }
        .uiTestID("agent-panel")
    }
}

/// One conversation and where the next message is written.
private struct AgentConversation: View {
    let project: ProjectModel
    @Bindable var agent: AgentModel
    let still: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            conversation
            Divider()
            AgentComposer(project: project, agent: agent, still: still)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if still {
                Text(modelTitle).font(.callout)
            } else {
                Picker("Model", selection: Binding(get: { agent.log.model }, set: { agent.choose(model: $0) })) {
                    ForEach(AgentModel.models, id: \.id) { Text($0.title).tag($0.id) }
                }
                .labelsHidden().fixedSize().disabled(agent.working).help("The model the agent uses here")
            }
            Spacer(minLength: 0)
            if let usage = agent.log.usage { UsageLabel(usage: usage, whole: true) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var modelTitle: String { AgentModel.models.first { $0.id == agent.log.model }?.title ?? agent.log.model ?? "" }

    @ViewBuilder private var conversation: some View {
        if agent.log.entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Say what to change. The agent edits this project and you see it happen.").font(.callout).foregroundStyle(.secondary)
                ForEach(["Cut the pauses", "Add a title here", "Make this clip calmer"], id: \.self) { text in
                    Button(text) { agent.draft = text }.buttonStyle(.bordered)
                }
                Text("“This” and “here” mean what is selected and where the playhead is. It is Claude Code, with your own login.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if still {
            Color.clear.overlay(alignment: .bottom) { VStack(alignment: .leading, spacing: 12) { rows }.padding(12) }.clipped()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) { rows }.padding(12)
            }
            // Follows the newest words, unless the user has scrolled up to read.
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(agent.log.entries) { AgentRow(entry: $0, agent: agent) }
        if agent.working, agent.log.entries.last?.state != .asking {
            HStack(spacing: 8) {
                if still { Image(systemName: "circle.dotted") } else { ProgressView().controlSize(.small) }
                Text(agent.stopping ? "Stopping" : "Working").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct AgentRow: View {
    let entry: ChatLog.Entry
    let agent: AgentModel
    @State private var open = false

    var body: some View {
        switch entry.role {
        case .user:
            Text(entry.text).font(.callout).textSelection(.enabled)
                .padding(8).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 24)
                .accessibilityLabel("You: \(entry.text)")
                .help(entry.time?.formatted(date: .abbreviated, time: .shortened) ?? "")
        case .agent:
            Text(Self.styled(entry.text)).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .note where entry.usage != nil:
            if let usage = entry.usage { UsageLabel(usage: usage) }
        case .note:
            Text(entry.text).font(.caption).foregroundStyle(.secondary)
        case .problem:
            Label(entry.text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red).textSelection(.enabled)
        case .step:
            if entry.state == .asking { question } else { step }
        }
    }

    /// Bold and code in the answer, with its line breaks.
    private static func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.text).font(.headline)
            if let detail = entry.detail { command(detail) }
            Text(entry.question ?? "").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Don’t Allow") { agent.answer(entry.id, allow: false) }.buttonStyle(.bordered)
                Button("Allow Once") { agent.answer(entry.id, allow: true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Surface.raised, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The agent asks: \(entry.text)")
    }

    private var step: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(entry.state == .failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).frame(width: 16)
                    Text(entry.text).lineLimit(open ? nil : 1).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(entry.detail == nil)
            .help(entry.detail == nil ? "" : "Show what it ran")
            .accessibilityLabel(entry.text).accessibilityValue(state)
            if open, let detail = entry.detail { command(detail).padding(.leading, 24) }
            ForEach(entry.edits ?? [], id: \.version) { edit in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(edit.summary).font(.caption).lineLimit(2)
                    Spacer(minLength: 0)
                    Button(agent.isNewest(edit) ? "Undo" : "Go Back") { agent.undo(edit) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(Surface.accent).disabled(agent.working)
                        .help(agent.isNewest(edit) ? "Undo this edit" : "Go back to before this edit. Later edits are undone too.")
                }
                .padding(.leading, 24)
            }
        }
    }

    private func command(_ text: String) -> some View {
        Text(text).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private var symbol: String {
        switch entry.state {
        case .running: "circle.dotted"
        case .failed: "exclamationmark.circle"
        case .refused: "hand.raised"
        default: "checkmark"
        }
    }

    private var state: String {
        switch entry.state {
        case .running: "Under way"
        case .failed: "Failed"
        case .refused: "Not allowed"
        default: "Done"
        }
    }
}

/// Where the message is written, with what "this" means right now.
private struct AgentComposer: View {
    let project: ProjectModel
    @Bindable var agent: AgentModel
    let still: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(subject, systemImage: "scope").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help("What “this” and “here” mean")
            HStack(alignment: .bottom, spacing: 8) {
                if still {
                    Text(agent.draft.isEmpty ? "Ask for a change" : agent.draft).foregroundStyle(agent.draft.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                } else {
                    TextField("Ask for a change", text: $agent.draft, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...8).focused($focused).padding(.vertical, 4)
                        // Return sends; ⇧Return or ⌥Return starts a new line.
                        .onKeyPress(.return, phases: .down) { press in
                            guard press.modifiers.isDisjoint(with: [.shift, .option]) else { return .ignored }
                            agent.send()
                            return .handled
                        }
                        .accessibilityLabel("Message to the agent").uiTestID("agent-message")
                }
                if agent.working {
                    IconButton("stop.fill", help: "Stop") { agent.stop() }.disabled(agent.stopping)
                } else {
                    IconButton("arrow.up.circle.fill", help: "Send (Return)") { agent.send() }.disabled(!agent.canSend)
                }
            }
            .font(.callout)
            .padding(8)
            .background(Surface.raised, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(12)
        .onAppear { if !still { focused = true } }
    }

    private var subject: String {
        let targets = project.timeline.selection.targets
        let time = TimeLabel.format(project.playback.time)
        if targets.count > 1 { return "\(targets.count) selected · \(time)" }
        guard let target = targets.first else { return "Nothing selected · \(time)" }
        let name: String = switch target {
        case .graphic(let id): project.content.inputs.project.cutaways.first { $0.id == id }?.title ?? "Graphic"
        case .picture: "V1 clip"
        case .caption: "Caption"
        case .audio(let id): project.content.inputs.project.audioMix?.tracks.first { $0.id == id }?.name ?? "Sound"
        }
        return "\(name) · \(time)"
    }
}
