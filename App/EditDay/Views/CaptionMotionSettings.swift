import EditDayCore
import EditDayGraphics
import EditDayPipeline
import SwiftUI

/// Text > Captions > Style: the word being said, how captions come in, and the color of keywords, under a sample that plays.
struct CaptionMotionSettings: View {
    let model: ProjectModel
    let style: CaptionStyle
    let colors: [String]
    let still: Bool

    private struct Choice<Value: Equatable>: Identifiable, Equatable {
        let value: Value, title: String
        var id: String { title }
    }

    private static let highlights = [Choice(value: CaptionHighlight.none, title: "Off"), Choice(value: .color, title: "Color"), Choice(value: .box, title: "Box")]
    private static let pops = [Choice(value: CaptionPop.none, title: "Off"), Choice(value: .card, title: "Caption"), Choice(value: .word, title: "Words")]

    var body: some View {
        let highlight = style.highlight ?? .none, pop = style.pop ?? .none
        VStack(alignment: .leading, spacing: 8) {
            Text("SPOKEN WORD").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            CaptionSampleView(style: style, still: still || model.playback.isPlaying)
            row("Highlight", Self.highlights, highlight, help: ["No word stands out", "The word being said takes the color", "A box behind the word being said"]) {
                CaptionStyleEdit(highlight: $0)
            }
            if highlight.isDrawn {
                ColorRow(title: "Highlight color", colors: colors, selected: style.highlightFill) { model.setCaptionStyle(CaptionStyleEdit(highlightColor: $0)) }
            }
            row("Pop in", Self.pops, pop, help: ["Captions are there at once", "Each caption grows into place", "Each word comes in when it is said"]) {
                CaptionStyleEdit(pop: $0)
            }
            ColorRow(title: "Keywords", colors: colors, selected: style.keywordFill) { model.setCaptionStyle(CaptionStyleEdit(keywordColor: $0)) }
            Text("Mark keywords by right-clicking a caption in Words.").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// An unknown kind from a newer version selects nothing.
    private func row<Value: Equatable>(_ title: String, _ choices: [Choice<Value>], _ current: Value, help: [String],
                                       edit: @escaping (Value) -> CaptionStyleEdit) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer(minLength: 8)
            SegmentedBar(options: choices, selection: Binding { choices.first { $0.value == current } ?? Choice(value: current, title: "") } set: {
                if $0.value != current { model.setCaptionStyle(edit($0.value)) }
            }, label: \.title, help: { choice in zip(choices, help).first { $0.0 == choice }?.1 ?? "" })
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// The look with three made-up words. It plays while something in it moves, unless the video does or motion is reduced.
private struct CaptionSampleView: View {
    let style: CaptionStyle
    let still: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: still || reduceMotion || CaptionLook(style) == nil)) { context in
            CaptionTile(style: style, height: 56, keyword: 2,
                        time: still || reduceMotion || CaptionLook(style) == nil ? CaptionSample.telling
                            : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: CaptionSample.length))
        }
        .accessibilityLabel("Sample of the caption style")
    }
}

/// Sample words on a dark tile, as over footage.
struct CaptionTile: View {
    let style: CaptionStyle
    let height: CGFloat
    var text = "Say it clearly"
    var keyword: Int?
    var time = CaptionSample.telling

    var body: some View {
        // The sample is an overlay at natural size: it is cropped by the fixed-size tile and never sizes it.
        LinearGradient(colors: [Color(white: 0.34), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
            .frame(maxWidth: .infinity).frame(height: height)
            .overlay {
                Image(decorative: CaptionSample.image(style: style, text: text, keyword: keyword, at: time, size: CGSize(width: height * 5.4, height: height * 2)), scale: 2)
                    .fixedSize()
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Marks the words of one caption as keywords, one chip per word.
struct CaptionKeywordChips: View {
    let model: ProjectModel
    let caption: CaptionItem

    var body: some View {
        let words = model.content.captionWords(caption.id)
        if !words.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Keywords").font(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 4) {
                    ForEach(words, id: \.pieces.lowerBound) { word in
                        Button { model.setKeywords(!word.isKeyword, caption: caption, places: [index(word, words)]) } label: {
                            Text(word.text).font(.caption.weight(word.isKeyword ? .semibold : .regular)).lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(word.isKeyword ? AnyShapeStyle(Surface.accent.opacity(0.25)) : AnyShapeStyle(.quaternary.opacity(0.6)),
                                            in: RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Keyword \(word.text)")
                        .accessibilityAddTraits(word.isKeyword ? .isSelected : [])
                        .help(word.isKeyword ? "Not a keyword" : "Show \"\(word.text)\" in the keyword color")
                    }
                }
            }
        }
    }

    private func index(_ word: CaptionWord, _ words: [CaptionWord]) -> Int { words.firstIndex(of: word) ?? 0 }
}

/// The same in the menu of a caption row.
struct CaptionKeywordMenu: View {
    let model: ProjectModel
    let caption: CaptionItem

    var body: some View {
        let words = model.content.captionWords(caption.id)
        Menu("Keywords") {
            ForEach(Array(words.enumerated()), id: \.offset) { i, word in
                Toggle(word.text, isOn: Binding { word.isKeyword } set: { model.setKeywords($0, caption: caption, places: [i]) })
            }
            Divider()
            Button("Mark All") { model.setKeywords(true, caption: caption, places: nil) }.disabled(words.allSatisfy(\.isKeyword))
            Button("Mark None") { model.setKeywords(false, caption: caption, places: nil) }.disabled(!words.contains(where: \.isKeyword))
        }
        .disabled(words.isEmpty)
    }
}
