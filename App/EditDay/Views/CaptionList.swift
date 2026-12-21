import EditDayPipeline
import SwiftUI

/// Caption cards in output order. Double-click a row to edit its text; Return saves, Esc cancels.
struct CaptionListView: View {
    @Bindable var model: ProjectModel
    @Environment(AppModel.self) private var app: AppModel?
    var scrollable = true

    var body: some View {
        if model.content.captions.isEmpty {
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

    private var rows: some View {
        ForEach(model.content.captions) { caption in
            CaptionRow(model: model, caption: caption).id(caption.id)
        }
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
                TextField("Caption text (empty hides the caption)", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityIdentifier("caption-field")
                    .onAppear {
                        draft = caption.text
                        target = model.captionTarget(caption)
                        originalCaption = caption
                        focused = true
                    }
                    .onChange(of: model.base) {
                        // An unrelated edit may advance the project base while this card is unchanged.
                        if originalCaption == caption, let refreshed = model.captionTarget(caption),
                           refreshed.wordsDigest == target?.wordsDigest,
                           refreshed.start == target?.start, refreshed.end == target?.end {
                            target = refreshed
                        }
                    }
                    .onSubmit {
                        if draft == caption.text {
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
                Text(caption.text).font(.system(size: 13)).lineLimit(2)
                    .accessibilityIdentifier("caption-text")
                if caption.overridden && model.captionTarget(caption)?.manualID == nil {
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
            if caption.overridden && model.captionTarget(caption)?.manualID == nil {
                Button("Reset to Generated Text") { model.setCaption(model.captionTarget(caption), text: nil) }
            }
        }
    }

    private var editing: Bool { model.editingCaption == caption.id }
}

enum TimeLabel {
    static func format(_ t: Double) -> String {
        let tenths = Int((max(t, 0) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}
