import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Kept source ranges as blocks. Dragging a block's edge cuts or restores whole words.
struct CutLane: View {
    let model: ProjectModel
    let viewport: TimelineViewport

    var body: some View {
        let entries = model.content.map.entries
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(entries.indices, id: \.self) { i in
                block(i, entries[i])
            }
            ghost(entries)
        }
    }

    private func block(_ index: Int, _ entry: TimelineMap.Entry) -> some View {
        let x = viewport.x(at: entry.outputStart)
        let width = max(entry.duration * viewport.pixelsPerSecond, 2)
        let handle = min(7, width / 3)
        return RoundedRectangle(cornerRadius: 5)
            .fill(Color.accentColor.opacity(index.isMultiple(of: 2) ? 0.38 : 0.26))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor.opacity(0.8)))
            .overlay(alignment: .leading) { edge(index, .leading, width: handle) }
            .overlay(alignment: .trailing) { edge(index, .trailing, width: handle) }
            .frame(width: max(width - 1, 1))
            .contentShape(Rectangle())
            .onTapGesture { model.playback.seek(to: entry.outputStart) }
            .offset(x: x)
    }

    private func edge(_ index: Int, _ edge: CutEdgeDrag.Edge, width: Double) -> some View {
        Color.white.opacity(0.22)
            .frame(width: width)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { model.timeline.dragChanged(.cutEdge(entry: index, edge: edge), translation: $0.translation.width) }
                .onEnded { _ in model.timeline.dragEnded() })
    }

    @ViewBuilder private func ghost(_ entries: [TimelineMap.Entry]) -> some View {
        if let drag = model.timeline.drag, case .cutEdge(let index, let side) = drag.target, entries.indices.contains(index) {
            let entry = entries[index]
            let from = viewport.x(at: side == .leading ? entry.outputStart : entry.outputEnd)
            let to = from + drag.deltaSeconds * viewport.pixelsPerSecond
            RoundedRectangle(cornerRadius: 4)
                .fill(tint(drag.change).opacity(0.35))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint(drag.change), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                .frame(width: max(abs(to - from), 1))
                .offset(x: min(from, to))
                .allowsHitTesting(false)
        }
    }

    private func tint(_ change: CutEdgeDrag.Change?) -> Color {
        switch change {
        case .remove: .red
        case .restore: .green
        case nil: .gray
        }
    }
}
