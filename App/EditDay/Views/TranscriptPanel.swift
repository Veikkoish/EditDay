import AppKit
import EditDayPipeline
import SwiftUI

/// Wrapping word flow. Drag or shift-click selects a range, click seeks, clicking a removed word restores it.
struct TranscriptFlow: View {
    let words: [TranscriptWord]
    let selection: ClosedRange<Int>?
    let current: Int?
    let changed: Set<Int>
    /// Word index → asset of the cutaway covering it.
    var cutaways: [Int: String] = [:]
    var rightToLeft = false
    var onSelect: (ClosedRange<Int>?) -> Void = { _ in }
    var onClick: (TranscriptWord) -> Void = { _ in }
    /// Word index being edited in place.
    var editing: Int?
    var onBeginEdit: (Int) -> Void = { _ in }
    var onEndEdit: (Int, String?) -> Void = { _, _ in }

    @State private var frames: [Int: CGRect] = [:]
    @State private var anchor: Int?
    @State private var dragStart: Int?
    /// The word the previous click restored: the second click of that double-click must not open the editor.
    @State private var restoredByClick: Int?

    var body: some View {
        FlowLayout(rightToLeft: rightToLeft) {
            ForEach(words) { word in
                chip(word)
                    .id(word.index)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("transcript")) } action: {
                        frames[word.index] = $0
                    }
            }
        }
        .coordinateSpace(.named("transcript"))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("transcript"))
                .onChanged { value in
                    guard editing == nil else { return }
                    if dragStart == nil { dragStart = hit(value.startLocation) }
                    guard let from = dragStart, moved(value), let to = hit(value.location) else { return }
                    onSelect(min(from, to)...max(from, to))
                }
                .onEnded { value in
                    defer { dragStart = nil }
                    if let editing {
                        // A click outside the field commits it (as focus loss); it does nothing else.
                        if hit(value.startLocation) != editing { NSApp?.keyWindow?.makeFirstResponder(nil) }
                        return
                    }
                    let clicks = NSApp?.currentEvent?.clickCount ?? 1
                    if !moved(value), clicks >= 2 {
                        if clicks == 2, let index = dragStart, index == anchor, index != restoredByClick,
                           words.first(where: { $0.index == index })?.kept == true {
                            onBeginEdit(index)
                        }
                        return
                    }
                    restoredByClick = nil
                    guard let index = dragStart else {
                        onSelect(nil)
                        return
                    }
                    if moved(value) {
                        anchor = index
                    } else if NSEvent.modifierFlags.contains(.shift), let a = anchor ?? selection?.lowerBound {
                        onSelect(min(a, index)...max(a, index))
                    } else if let word = words.first(where: { $0.index == index }) {
                        anchor = index
                        if !word.kept { restoredByClick = index }
                        onSelect(word.kept ? index...index : nil)
                        onClick(word)
                    }
                }
        )
    }

    @ViewBuilder private func chip(_ word: TranscriptWord) -> some View {
        if word.index == editing {
            WordEditField(text: word.text) { onEndEdit(word.index, $0) }
        } else {
            WordChip(word: word, selected: selection?.contains(word.index) ?? false,
                     current: word.index == current, changed: changed.contains(word.index), cutaway: cutaways[word.index])
        }
    }

    private func moved(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.width) + abs(value.translation.height) > 4
    }

    private func hit(_ point: CGPoint) -> Int? {
        frames.first { $0.value.insetBy(dx: -2, dy: -3).contains(point) }?.key
    }
}

/// In-place editor for one word. Return or focus loss commits, Esc cancels; `onEnd` is called once.
struct WordEditField: View {
    let text: String
    let onEnd: (String?) -> Void
    @State private var draft = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .fixedSize()
            .frame(minWidth: 30)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(Surface.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Surface.accent))
            .focused($focused)
            .accessibilityIdentifier("word-field")
            .onAppear {
                draft = text
                focused = true
            }
            .onSubmit { finish(draft) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { was, now in
                if was, !now { finish(draft) }
            }
            .onDisappear { finish(draft) }
    }

    private func finish(_ result: String?) {
        guard !finished else { return }
        finished = true
        // An emptied field is treated as a cancel: a word cannot be empty.
        if let result, result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return onEnd(nil) }
        onEnd(result)
    }
}

struct WordChip: View {
    let word: TranscriptWord
    let selected: Bool
    let current: Bool
    let changed: Bool
    var cutaway: String?

    var body: some View {
        if let cutaway {
            chip.help("Cutaway: \(cutaway)")
        } else {
            chip
        }
    }

    private var chip: some View {
        Text(word.text)
            .font(.system(size: 13))
            .strikethrough(!word.kept)
            .foregroundStyle(word.kept ? (current ? Color.white : Color.primary) : Color.secondary)
            .opacity(word.kept ? 1 : 0.55)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(background, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityIdentifier("word-\(word.index)")
            .accessibilityValue(word.kept ? "kept" : "removed")
    }

    private var background: Color {
        if current { return Surface.accent }
        if selected { return Surface.accent.opacity(0.28) }
        if changed { return .yellow.opacity(0.4) }
        if cutaway != nil { return Lane.picture.opacity(0.30) }
        return .clear
    }
}

/// Transcript tab content; `scrollable` is off in snapshots (ImageRenderer doesn't draw ScrollViews).
struct TranscriptView: View {
    @Environment(AppModel.self) private var app: AppModel?
    @Bindable var model: ProjectModel
    var scrollable = true

    var body: some View {
        let project = model.content.inputs.project
        VStack(alignment: .leading, spacing: 6) {
            if let progress = model.workflowProgress {
                HStack { ProgressView().controlSize(.small); Text(progress) }
            } else if !project.sources.contains(where: { $0.role == .talent }) {
                ImportFootageButton()
            } else if project.canStartAutomaticEdit && model.content.transcript.isEmpty && project.transcript == nil {
                Button("Transcribe First Clip Locally") { app?.startWorkflow(model, transcribe: true) }
                    .disabled(app?.importing == true)
                Text("Uses the local Whisper model.").font(.caption)
                ProjectLanguagePicker(model: model)
                ProjectLanguageNote(model: model)
            } else if model.content.transcript.isEmpty {
                EmptyHint(text: "No transcript yet. Transcribe the source audio to edit by words.")
                Button("Transcribe Locally") { app?.startWorkflow(model, transcribe: true) }
                    .disabled(app?.importing == true)
                ProjectLanguagePicker(model: model)
                ProjectLanguageNote(model: model)
            }
            if !model.content.transcript.isEmpty {
                if model.workflowProgress == nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { roughCut; TranscribeAgainButton(model: model); ProjectLanguagePicker(model: model) }
                        // Two rows at most: the words need the room.
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) { roughCut; ProjectLanguagePicker(model: model).labelsHidden().frame(maxWidth: 200) }
                            TranscribeAgainButton(model: model)
                        }
                    }
                    ProjectLanguageNote(model: model)
                }
                transcript
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var roughCut: some View {
        if model.canRoughCut {
            Button("Create Rough Cut") { app?.startWorkflow(model, transcribe: false) }
                .disabled(app?.importing == true)
                .help("Cuts long pauses and sentences you started again. Clips without speech stay as they are.")
        }
    }

    @ViewBuilder private var transcript: some View {
        if scrollable {
            ScrollViewReader { proxy in
                ScrollView {
                    flow
                }
                .onChange(of: model.currentWord) { _, word in
                    if let word, model.playback.isPlaying { proxy.scrollTo(word) }
                }
            }
        } else {
            Color.clear.overlay(alignment: .top) { flow }.clipped()
        }
    }

    private var flow: some View {
        TranscriptFlow(
            words: model.content.transcript, selection: model.selection, current: model.currentWord,
            changed: model.changedWords, cutaways: model.content.cutawayAssetsByWord,
            rightToLeft: model.content.inputs.words?.spoken.isRightToLeft == true,
            onSelect: { range in
                NSApp?.keyWindow?.makeFirstResponder(nil)
                model.selection = range
            },
            onClick: { word in
                if let t = word.outputStart {
                    model.playback.seek(to: t)
                } else {
                    model.restore(word.index...word.index)
                }
            },
            editing: model.editingWord?.index,
            onBeginEdit: { index in
                model.selection = nil
                model.beginWordEdit(index)
            },
            onEndEdit: { model.endWordEdit($0, text: $1) })
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Replaces the transcript with what the timeline plays now.
struct TranscribeAgainButton: View {
    @Environment(AppModel.self) private var app: AppModel?
    let model: ProjectModel

    var body: some View {
        Button("Transcribe Timeline Again") { app?.startWorkflow(model, transcribe: true) }
            .disabled(app?.importing == true)
            .help("Transcribes the edited timeline as it sounds now and rebuilds the captions. Word fixes and captions you added stay.")
    }
}

struct EmptyHint: View {
    let text: String

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension SessionContent {
    /// Word index → asset of the cutaway on screen at the word's output midpoint.
    var cutawayAssetsByWord: [Int: String] {
        let cutaways = timeline.cutaways
        guard !cutaways.isEmpty else { return [:] }
        var out: [Int: String] = [:]
        for word in transcript where word.kept {
            guard let start = word.outputStart, let end = word.outputEnd else { continue }
            let mid = (start + end) / 2
            if let c = cutaways.first(where: { mid >= $0.outputStart && mid < $0.outputEnd }) { out[word.index] = c.asset }
        }
        return out
    }
}
