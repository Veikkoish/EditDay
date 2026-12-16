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
    var onSelect: (ClosedRange<Int>?) -> Void = { _ in }
    var onClick: (TranscriptWord) -> Void = { _ in }

    @State private var frames: [Int: CGRect] = [:]
    @State private var anchor: Int?
    @State private var dragStart: Int?

    var body: some View {
        FlowLayout {
            ForEach(words) { word in
                WordChip(word: word, selected: selection?.contains(word.index) ?? false,
                         current: word.index == current, changed: changed.contains(word.index), cutaway: cutaways[word.index])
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
                    if dragStart == nil { dragStart = hit(value.startLocation) }
                    guard let from = dragStart, moved(value), let to = hit(value.location) else { return }
                    onSelect(min(from, to)...max(from, to))
                }
                .onEnded { value in
                    defer { dragStart = nil }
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
                        onSelect(word.kept ? index...index : nil)
                        onClick(word)
                    }
                }
        )
    }

    private func moved(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.width) + abs(value.translation.height) > 4
    }

    private func hit(_ point: CGPoint) -> Int? {
        frames.first { $0.value.insetBy(dx: -2, dy: -3).contains(point) }?.key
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
    }

    private var background: Color {
        if current { return .accentColor }
        if selected { return .accentColor.opacity(0.28) }
        if changed { return .yellow.opacity(0.4) }
        if cutaway != nil { return .teal.opacity(0.28) }
        return .clear
    }
}

/// Transcript tab content; `scrollable` is off in snapshots (ImageRenderer doesn't draw ScrollViews).
struct TranscriptView: View {
    @Bindable var model: ProjectModel
    var scrollable = true

    var body: some View {
        if model.content.transcript.isEmpty {
            EmptyHint(text: "No transcript yet. Run fb transcribe (or ask Claude Code to edit the video).")
        } else if scrollable {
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
            })
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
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
