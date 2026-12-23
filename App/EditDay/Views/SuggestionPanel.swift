import EditDayPipeline
import SwiftUI

/// Places worth a look. A click goes there; fillers and pauses can be previewed and cut, the rest is up to the user.
struct SuggestionPanel: View {
    let model: ProjectModel
    var scrollable = true

    var body: some View {
        VStack(spacing: 0) {
            if model.suggestions.isEmpty {
                EmptyHint(text: model.content.transcript.isEmpty ? "Suggestions come from the transcript. Transcribe first."
                    : "Nothing to suggest.")
            } else if scrollable {
                ScrollView { LazyVStack(spacing: 0) { rows } }
            } else {
                VStack(spacing: 0) { rows }
                Spacer(minLength: 0)
            }
            if model.dismissedSuggestions > 0 {
                Divider()
                HStack(spacing: 8) {
                    Text("\(model.dismissedSuggestions) dismissed").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Show Again") { model.restoreSuggestions() }.controlSize(.small)
                        .accessibilityIdentifier("suggestions-restore")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
    }

    private var rows: some View {
        ForEach(model.suggestions) { SuggestionRow(suggestion: $0, model: model) }
    }
}

private struct SuggestionRow: View {
    let suggestion: EditorSuggestion
    let model: ProjectModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button { model.visit(suggestion) } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.callout).lineLimit(1)
                        HStack(spacing: 8) {
                            Text(TimeLabel.format(suggestion.start)).monospacedDigit().fixedSize()
                            Text(detail).lineLimit(1)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go to \(TimeLabel.format(suggestion.start))")
            .accessibilityIdentifier("suggestion-\(suggestion.id)")
            if suggestion.canAccept {
                IconButton("play", help: "Play it without this part") { model.preview(suggestion) }
                IconButton("scissors", help: "Cut this part") { model.accept(suggestion) }
            }
            IconButton("xmark", help: "Dismiss") { model.dismiss(suggestion) }
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 4)
        .background(Color.primary.opacity(hovering ? 0.08 : 0))
        .onHover { hovering = $0 }
    }

    private var symbol: String {
        switch suggestion.kind {
        case .filler: "text.badge.minus"
        case .pause: "pause"
        case .emphasis: "textformat"
        case .broll: "photo"
        case .hook: "flag"
        }
    }

    private var title: String {
        switch suggestion.kind {
        case .filler: "Filler word"
        case .pause: "Long pause"
        case .emphasis: "Emphasis?"
        case .broll: "Picture here?"
        case .hook: "Opening"
        }
    }

    private var detail: String {
        suggestion.kind == .pause ? "cut \(String(format: "%.1f", suggestion.end - suggestion.start)) s" : "“\(suggestion.detail)”"
    }
}
