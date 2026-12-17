import EditDayCore
import EditDayPipeline
import SwiftUI

/// Caption cards in output time. Click selects a card; split and merge are in its context menu and the inspector.
struct CaptionStrip: View {
    let model: ProjectModel
    let viewport: TimelineViewport

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.04))
            ForEach(model.content.captions) { caption in
                block(caption)
            }
        }
    }

    private func block(_ caption: CaptionItem) -> some View {
        let x = viewport.x(at: caption.outputStart)
        let width = max((caption.outputEnd - caption.outputStart) * viewport.pixelsPerSecond, 2)
        let selected = model.timeline.selected == .card(caption.card)
        return RoundedRectangle(cornerRadius: 4)
            .fill(Color.yellow.opacity(selected ? 0.45 : (caption.overridden ? 0.32 : 0.22)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Color.white : Color.yellow.opacity(0.6)))
            .overlay(alignment: .leading) {
                if width > 26 {
                    Text(caption.text).font(.system(size: 9)).lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(width: width, alignment: .leading)
                        .clipped()
                }
            }
            .frame(width: max(width - 1, 1))
            .contentShape(Rectangle())
            .onTapGesture {
                model.timeline.select(.card(caption.card))
                if !(model.playback.time >= caption.outputStart && model.playback.time < caption.outputEnd) {
                    model.playback.seek(to: caption.outputStart)
                }
            }
            .contextMenu {
                Button("Split at Playhead Word") { model.timeline.splitAtPlayhead(card: caption.card) }
                Button("Merge with Next") { model.timeline.mergeWithNext(card: caption.card) }
                    .disabled(caption.card + 1 >= model.content.inputs.detailed.cards.count)
            }
            .help(caption.text)
            .offset(x: x)
    }
}
