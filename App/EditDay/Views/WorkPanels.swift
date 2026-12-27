import EditDayCore
import SwiftUI

extension EditorPanel {
    var title: String {
        switch self {
        case .text: "Text"
        case .sources: "Media"
        case .graphics: "Graphics"
        case .blender: "Blender"
        case .colors: "Colors"
        case .mixer: "Mixer"
        case .agent: "Agent"
        }
    }

    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .sources: "photo.on.rectangle"
        case .graphics: "wand.and.stars"
        case .blender: "cube"
        case .colors: "camera.filters"
        case .mixer: "slider.vertical.3"
        case .agent: "bubble.left.and.text.bubble.right"
        }
    }

    var help: String {
        switch self {
        case .text: "Transcript, captions and text cards (⌘1)"
        case .sources: "Media, audio and pictures from the web (⌘3)"
        case .graphics: "Colors, lines and words of the animated graphics (⌘8)"
        case .blender: "3D shots: try a frame, then render"
        case .colors: "Color grading (⌘6)"
        case .mixer: "Levels of every sound row, and the final loudness (⌘9)"
        case .agent: "Ask the agent to edit this project (⌘7)"
        }
    }
}

/// The top bar's panel buttons. A click opens or closes a panel; the context menu picks its side.
struct PanelButtons: View {
    let panels: PanelsModel
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(EditorPanel.allCases) { panel in
                PanelButton(panel: panel, open: panels.isOpen(panel), compact: compact) { panels.toggle(panel) }
                    .contextMenu {
                        Button("Show on the Left") { panels.show(panel, in: .leading) }
                        Button("Show on the Right") { panels.show(panel, in: .trailing) }
                    }
            }
        }
    }
}

private struct PanelButton: View {
    let panel: EditorPanel
    let open: Bool
    let compact: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: panel.symbol)
                if !compact { Text(panel.title).fixedSize() }
            }
            .font(.callout)
            .foregroundStyle(open ? Surface.accent : .primary)
            .padding(.horizontal, 8)
            .frame(minWidth: 28, minHeight: 28)
            .background(open ? Surface.accent.opacity(0.15) : .primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(panel.help)
        .accessibilityLabel(panel.title)
        .accessibilityAddTraits(open ? .isSelected : [])
        .accessibilityIdentifier("panel-\(panel.rawValue)")
    }
}

/// The view behind each panel button.
struct WorkPanel: View {
    let panel: EditorPanel
    let model: ProjectModel
    var scrollable = true

    var body: some View {
        switch panel {
        case .text: BottomPanel(model: model, scrollable: scrollable, tabs: [.transcript, .captions, .text, .review])
        case .sources: BottomPanel(model: model, scrollable: scrollable, tabs: [.media, .audio, .images], usesMediaTab: true)
        case .graphics: GraphicsPanel(model: model, still: !scrollable)
        case .blender: BlenderPanel(model: model, shots: model.blender, still: !scrollable)
        case .mixer: Mixer(model: model, still: !scrollable)
        case .colors: ColorPanel(project: model, color: model.color, scrollable: scrollable)
        case .agent: AgentPanel(project: model, agents: model.agents, still: !scrollable)
        }
    }
}
