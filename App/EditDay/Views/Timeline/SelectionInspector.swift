import EditDayCore
import EditDayPipeline
import SwiftUI

/// Inspector for the timeline selection: a cutaway (source, crop or motion values) or a caption card.
struct SelectionInspector: View {
    let model: ProjectModel
    /// Snapshot mode: no ScrollView and no AppKit-backed controls (ImageRenderer draws neither).
    var still = false

    var body: some View {
        if still {
            Color.clear.overlay(alignment: .top) { content }.clipped()
        } else {
            ScrollView { content }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.timeline.selected {
        case .cutaway(let id):
            if let block = model.timeline.blocks.first(where: { $0.id == id }) {
                CutawayInspector(model: model, block: block, still: still).id(id)
            } else {
                hint
            }
        case .card(let card):
            CardInspector(model: model, card: card)
        case nil:
            hint
        }
    }

    private var hint: some View {
        Text("Select a cutaway or a caption in the timeline.")
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity)
    }
}

struct CutawayInspector: View {
    let model: ProjectModel
    let block: CutawayBlock
    var still: Bool

    var body: some View {
        let c = block.cutaway
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(CutawayBlockView.title(c), systemImage: CutawayBlockView.icon(c.kind.rawValue))
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                Text(c.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                row("Time", "\(TimeLabel.format(block.range.lowerBound)) – \(TimeLabel.format(block.range.upperBound))")
                row("Anchors", "\(describe(c.start)) – \(describe(c.end))")
                if let asset = c.asset { row("File", asset) }
                if let source = sidecar(c.asset) {
                    row("Source", source.service)
                    if let license = source.license { row("License", license) }
                    if let credit = source.attribution { row("Credit", credit) }
                    if let page = source.pageURL ?? source.url { row("Link", page) }
                }
                if block.shown == nil { row("Note", "not shown in the current render") }
            }
            Divider()
            if c.kind == .motion {
                MotionInspector(model: model, cutaway: c, still: still)
            } else {
                CropEditor(model: model, cutaway: c, still: still)
                Button("Swap File…") { model.timeline.chooseSwapFile(c.id) }
            }
            Divider()
            Button(role: .destructive) { model.timeline.deleteCutaway(c.id) } label: {
                Label("Delete cutaway", systemImage: "trash")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(12)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Text(value).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
        }
    }

    private func describe(_ anchor: EditDayCore.Anchor) -> String {
        switch anchor {
        case .word(let i):
            let words = model.content.transcript
            return words.indices.contains(i) ? "\(words[i].text) (\(i))" : "word \(i)"
        case .t(let t): return TimeLabel.format(t)
        }
    }

    private func sidecar(_ asset: String?) -> AssetSource? {
        guard let asset else { return nil }
        let url = AssetSource.sidecarURL(for: model.directory.appendingPathComponent(asset))
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AssetSource.self, from: data)
    }
}

struct CardInspector: View {
    let model: ProjectModel
    let card: Int

    var body: some View {
        let cards = model.content.inputs.detailed.cards
        let shown = model.content.captions.filter { $0.card == card }
        let word = model.content.wordIndex(atOutput: model.playback.time)
        VStack(alignment: .leading, spacing: 12) {
            Label("Caption \(card)", systemImage: "captions.bubble").font(.system(size: 13, weight: .semibold))
            if let first = shown.first {
                Text(shown.map(\.text).joined(separator: " ")).font(.system(size: 13))
                Text("\(TimeLabel.format(first.outputStart)) – \(TimeLabel.format(shown.last?.outputEnd ?? first.outputEnd))")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                if first.overridden {
                    Text("Text is overridden. Splitting or merging clears the override.")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            Divider()
            Button {
                model.timeline.splitAtPlayhead(card: card)
            } label: {
                Label("Split at playhead word", systemImage: "scissors")
            }
            .disabled(!canSplit(word))
            Text("Put the playhead on the first word of the new caption.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            Button {
                model.timeline.mergeWithNext(card: card)
            } label: {
                Label("Merge with next", systemImage: "arrow.right.to.line")
            }
            .disabled(card + 1 >= cards.count)
        }
        .disabled(model.timeline.committing)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func canSplit(_ word: Int?) -> Bool {
        guard let word, model.content.inputs.detailed.cards.indices.contains(card) else { return false }
        let c = model.content.inputs.detailed.cards[card]
        // Cheap test first: the full check rebuilds the caption timeline.
        if let first = c.firstWord, let last = c.lastWord, word <= first || word > last { return false }
        return ProjectSession.canSplit(card: card, beforeWord: word, content: model.content)
    }
}
