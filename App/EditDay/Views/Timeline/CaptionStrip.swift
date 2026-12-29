import EditDayCore
import EditDayPipeline
import SwiftUI

/// Caption cards in output time. Click selects a card; split and merge are in its context menu and the inspector.
struct CaptionStrip: View {
    let model: ProjectModel
    let viewport: TimelineViewport

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.04))
            ForEach(model.content.captions) { caption in
                if model.content.timeline.captions.indices.contains(caption.id),
                   caption.outputEnd >= viewport.origin, viewport.x(at: caption.outputStart) <= max(model.timeline.width, 1200) {
                    block(caption, target: .caption(model.content.timeline.captions[caption.id].id))
                }
            }
            ForEach(model.content.hiddenCaptions) { caption in
                if caption.outputEnd >= viewport.origin {
                    RoundedRectangle(cornerRadius: 4).fill(Lane.caption.opacity(0.22))
                        .overlay(alignment: .leading) { Text(caption.text).font(.system(size: 9)).lineLimit(1).padding(.horizontal, 4) }
                        .modifier(SwitchedOff(off: true))
                        .frame(width: max(1, (caption.outputEnd - caption.outputStart) * viewport.pixelsPerSecond - 0.5))
                        .contextMenu { Button("Show Caption") { model.showCaption(caption) } }
                        .help("Hidden: \(caption.text)")
                        .offset(x: viewport.x(at: caption.outputStart))
                }
            }
            DragPreview(drag: model.timeline.drag, lane: TimelineModel.captionLane, viewport: viewport)
        }
    }

    private func block(_ caption: CaptionItem, target: PrecisionTarget) -> some View {
        let x = viewport.x(at: caption.outputStart)
        let width = max((caption.outputEnd - caption.outputStart) * viewport.pixelsPerSecond, 1)
        let selected = model.timeline.selection.contains(target)
        return RoundedRectangle(cornerRadius: 4)
            .fill(Lane.caption.opacity(selected ? 0.40 : (caption.overridden ? 0.32 : 0.22)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Surface.accent : Lane.caption.opacity(width > 8 ? 0.55 : 0.18)))
            .overlay(alignment: .leading) {
                if width + min(0, x) > 26 {
                    Text(caption.shownText).font(.system(size: 9)).lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(width: width + min(0, x), alignment: .leading)
                        .clipped().offset(x: max(0, -x))
                }
            }
            .modifier(TrimHandles(timeline: model.timeline, target: target, width: width))
            .frame(width: max(width - 0.5, 1))
            .contentShape(Rectangle())
            .onTapGesture {
                model.timeline.click(target)
                if !(model.playback.time >= caption.outputStart && model.playback.time < caption.outputEnd) {
                    model.playback.seek(to: caption.outputStart)
                }
            }
            .contextMenu {
                ClipMenu(timeline: model.timeline, target: target)
                Button("Edit Text") { model.bottomTab = .captions; model.editingCaption = caption.id }
                Button("Merge with Next") { model.timeline.mergeWithNext(card: caption.card) }
                    .disabled(model.content.timeline.captions[caption.id].isManual || caption.card < 0 || caption.card + 1 >= model.content.inputs.detailed.cards.count)
            }
            .help(caption.shownText)
            .offset(x: x)
    }
}

/// How an item that is switched off looks: faded, with a crossed eye.
struct SwitchedOff: ViewModifier {
    let off: Bool

    func body(content: Content) -> some View {
        content.opacity(off ? 0.35 : 1)
            .overlay(alignment: .trailing) {
                if off {
                    Image(systemName: "eye.slash").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.trailing, 10).allowsHitTesting(false).accessibilityLabel("Hidden")
                }
            }
    }
}
