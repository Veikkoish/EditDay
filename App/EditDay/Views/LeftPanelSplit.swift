import EditDayCore
import SwiftUI

/// A remembered split with a minimum usable height for both panels.
struct LeftPanelSplit: View {
    let model: ProjectModel
    var scrollable = true
    @AppStorage("leftPanelSplitRatio") private var ratio = 0.55
    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let room = max(0, geo.size.height - 6)
            let top = EditorLayout.leftPanelHeight(available: room, ratio: ratio)
            VStack(spacing: 0) {
                BottomPanel(model: model, scrollable: scrollable, tabs: [.transcript, .captions, .text])
                    .frame(height: top)
                Rectangle().fill(Color.white.opacity(0.10)).frame(height: 6)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let start = dragStart ?? top
                            dragStart = start
                            let height = EditorLayout.leftPanelHeight(available: room,
                                                                     ratio: (start + value.translation.height) / max(1, room))
                            ratio = height / max(1, room)
                        }
                        .onEnded { _ in dragStart = nil })
                    .onTapGesture(count: 2) { ratio = 0.55 }
                    .help("Drag to resize panels; double-click to reset")
                    .accessibilityLabel("Resize transcript and media panels")
                BottomPanel(model: model, scrollable: scrollable, tabs: [.media, .audio], usesMediaTab: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
