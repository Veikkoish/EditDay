import EditDayCore
import EditDayPipeline
import SwiftUI

/// Caption cards in output order. Double-click a row to edit its text; Return saves, Esc cancels.
/// Text > Captions: their words, or how all of them look.
struct CaptionsTab: View {
    @Bindable var model: ProjectModel
    var scrollable = true

    private enum Part: String, CaseIterable, Identifiable {
        case words = "Words", style = "Style"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SegmentedBar(options: Part.allCases, selection: Binding { model.captionStyleOpen ? .style : .words } set: { model.captionStyleOpen = $0 == .style },
                         label: { $0.rawValue })
                .padding(.horizontal, 12).padding(.top, 8)
            if model.captionStyleOpen { StyleInspector(model: model, still: !scrollable) } else {
                VStack(alignment: .leading, spacing: 4) {
                    if !model.content.captions.isEmpty { CaptionLanguageMenu(model: model) }
                    SubtitleImportMenu(model: model)
                }
                .padding(.horizontal, 12).padding(.top, 8)
                CaptionListView(model: model, scrollable: scrollable)
            }
        }
    }
}

struct CaptionListView: View {
    @Bindable var model: ProjectModel
    @Environment(AppModel.self) private var app: AppModel?
    var scrollable = true

    var body: some View {
        if model.content.captions.isEmpty, model.content.hiddenCaptions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                EmptyHint(text: "No captions yet.")
                if let progress = model.workflowProgress {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.caption)
                } else if !model.content.transcript.isEmpty {
                    Button("Generate Captions") { model.generateCaptions() }
                    TranscribeAgainButton(model: model)
                } else if !model.content.inputs.project.sources.contains(where: { $0.role == .talent }) {
                    ImportFootageButton()
                } else {
                    Button("Transcribe Locally") { app?.startWorkflow(model, transcribe: true) }
                        .disabled(app?.importing == true)
                }
            }
            .padding(8)
        } else if scrollable {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) { rows }.padding(8)
                }
                .onAppear { if let id = model.editingCaption { proxy.scrollTo(id) } }
                .onChange(of: model.editingCaption) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        } else {
            Color.clear
                .overlay(alignment: .top) { VStack(alignment: .leading, spacing: 2) { rows }.padding(8) }
                .clipped()
        }
    }

    /// A hidden caption stands where it would show.
    @ViewBuilder private var rows: some View {
        let captions = model.content.captions, hidden = model.content.hiddenCaptions
        if hidden.isEmpty {
            ForEach(captions) { CaptionRow(model: model, caption: $0).id($0.id) }
        } else {
            ForEach(captions) { caption in
                let previous = caption.id > 0 ? captions[caption.id - 1].outputStart : -1
                ForEach(hidden.filter { previous <= $0.outputStart && $0.outputStart < caption.outputStart }) { HiddenCaptionRow(model: model, caption: $0) }
                CaptionRow(model: model, caption: caption).id(caption.id)
            }
            ForEach(hidden.filter { $0.outputStart >= captions.last?.outputStart ?? -1 }) { HiddenCaptionRow(model: model, caption: $0) }
        }
    }
}

private struct HiddenCaptionRow: View {
    let model: ProjectModel
    let caption: HiddenCaption

    var body: some View {
        HStack(spacing: 10) {
            Text(TimeLabel.format(caption.outputStart))
                .font(.system(size: 11).monospacedDigit())
                .frame(width: 52, alignment: .trailing)
            Text(caption.text).font(.system(size: 13)).lineLimit(2)
            Image(systemName: "eye.slash").imageScale(.small).accessibilityLabel("Hidden")
            Spacer(minLength: 0)
            Button("Show") { model.showCaption(caption) }
                .controlSize(.small)
                .help("Show this caption again, with its generated text")
                .accessibilityIdentifier("caption-show-\(caption.manualID ?? String(caption.card))")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { model.playback.seek(to: caption.outputStart) }
    }
}

struct CaptionRow: View {
    @Bindable var model: ProjectModel
    let caption: CaptionItem
    @State private var draft = ""
    /// Captured when editing starts.
    @State private var target: CaptionTarget?
    @State private var originalCaption: CaptionItem?
    @State private var submitting = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(TimeLabel.format(caption.outputStart))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
            if model.editingCaption == caption.id {
                TextField(model.captionPrompt, text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityIdentifier("caption-field")
                    .onAppear {
                        draft = model.editedText(caption)
                        target = model.editTarget(caption)
                        originalCaption = caption
                        focused = true
                    }
                    .onChange(of: model.base) {
                        // An unrelated edit may advance the project base while this card is unchanged.
                        if originalCaption == caption, let refreshed = model.editTarget(caption), refreshed.translation == target?.translation,
                           refreshed.wordsDigest == target?.wordsDigest,
                           refreshed.start == target?.start, refreshed.end == target?.end {
                            target = refreshed
                        }
                    }
                    .onSubmit {
                        if model.isUnchanged(draft, caption, submitted: true) {
                            model.editingCaption = nil
                        } else if !submitting {
                            submitting = true
                            Task {
                                let saved = await model.submitCaption(target, text: draft)
                                submitting = false
                                if saved, model.editingCaption == caption.id { model.editingCaption = nil }
                            }
                        }
                    }
                    .disabled(submitting)
                    .onExitCommand { model.editingCaption = nil }
                Button("Cancel") { model.editingCaption = nil }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    text.font(.system(size: 13)).lineLimit(2)
                        .foregroundStyle(translating && caption.translation == nil || caption.continues ? .secondary : .primary)
                        .accessibilityIdentifier("caption-text")
                    if translating, caption.translation != nil { Text(caption.text).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                if !translating, caption.overridden && model.captionTarget(caption)?.manualID == nil {
                    Text("edited")
                        .font(.system(size: 10))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.orange.opacity(0.25), in: Capsule())
                        .help("Generated: \(caption.originalText)")
                    Button {
                        model.setCaption(model.captionTarget(caption), text: nil)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.plain)
                    .help("Reset to the generated text")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(model.changedCards.contains(caption.card) ? Color.yellow.opacity(0.3) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).onEnded { model.editingCaption = caption.id }, including: editing ? .subviews : .all)
        .simultaneousGesture(TapGesture().onEnded {
            if !editing { model.playback.seek(to: caption.outputStart) }
        })
        .contextMenu {
            Button("Edit Text") { model.editingCaption = caption.id }
            if !translating { CaptionKeywordMenu(model: model, caption: caption) }
            if caption.overridden && model.captionTarget(caption)?.manualID == nil {
                Button("Reset to Generated Text") { model.setCaption(model.captionTarget(caption), text: nil) }
            }
        }
    }

    private var editing: Bool { model.editingCaption == caption.id }

    private var translating: Bool { model.content.shownTranslation != nil }

    /// Keywords are bold.
    private var text: Text {
        if let translation = caption.translation { return Text(translation) }
        let words = model.content.captionWords(caption.id)
        guard words.contains(where: \.isKeyword) else { return Text(caption.text) }
        return Text(words.reduce(into: AttributedString()) { out, word in
            let before = String(out.characters)
            var piece = AttributedString((TextPieces.needsSpace(before, word.text) ? " " : "") + word.text)
            if word.isKeyword { piece.inlinePresentationIntent = .stronglyEmphasized }
            out += piece
        })
    }
}

enum TimeLabel {
    static func format(_ t: Double) -> String {
        let tenths = Int((max(t, 0) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}
