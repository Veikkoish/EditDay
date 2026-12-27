import EditDayCore
import EditDayPipeline
import SwiftUI

/// The Graphics panel: every animated graphic of the video, and all settings of the selected one. The selection is
/// the timeline's.
struct GraphicsPanel: View {
    let model: ProjectModel
    var still = false
    @State private var tab = Tab.video

    private enum Tab: String, CaseIterable, Identifiable {
        case video = "In This Video", add = "Add"
        var id: String { rawValue }
    }

    private var graphics: [CutawayBlock] { model.timeline.blocks.filter { $0.cutaway.kind == .motion }.sorted { $0.range.lowerBound < $1.range.lowerBound } }
    private var chosen: CutawayBlock? {
        guard case .graphic(let id) = model.timeline.selected else { return nil }
        return graphics.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { SegmentedBar(options: Tab.allCases, selection: $tab) { $0.rawValue }; Spacer(minLength: 0) }
                .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if still { content } else { ScrollView { content } }
        }
        .onChange(of: model.timeline.selected) { if chosen != nil { tab = .video } }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if tab == .add { starters } else if graphics.isEmpty {
                EmptyHint(text: "No animated graphics yet.")
                Button("Add a Graphic") { tab = .add }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8, alignment: .top)], spacing: 8) {
                    ForEach(graphics) { block in
                        ClipCard(model: model, cutaway: block.cutaway, title: block.cutaway.title, detail: TimeLabel.format(block.range.lowerBound),
                                 selected: block.id == chosen?.id) {
                            model.timeline.select(.graphic(block.id))
                            if !block.range.contains(model.playback.time) { model.playback.seek(to: (block.range.lowerBound + block.range.upperBound) / 2) }
                        }
                    }
                }
                Divider()
                if let chosen { settings(chosen.cutaway) } else {
                    Text("Choose a graphic to change it.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func settings(_ cutaway: Cutaway) -> some View {
        let locked = model.timeline.isLocked(.graphic(cutaway.id))
        VStack(alignment: .leading, spacing: 8) {
            Text(cutaway.title).font(.headline).lineLimit(1)
            if locked { Text("Its track is locked.").font(.caption).foregroundStyle(.orange) }
            MotionInspector(model: model, cutaway: cutaway, still: still).id(cutaway.id).disabled(locked)
            Button("Use These Colors in Every Graphic") { model.timeline.useLook(of: cutaway.id) }
                .disabled(graphics.count < 2 || model.timeline.committing)
                .help("Copies text, accent and line color to the other graphics, except on locked tracks")
                .padding(.top, 8)
        }
    }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(GraphicStarter.all) { starter in
                Button { model.timeline.addGraphic(starter) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: starter.symbol).frame(width: 20).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(starter.name).font(.callout.weight(.semibold))
                            Text(starter.hint).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "plus").foregroundStyle(.secondary)
                    }
                    .padding(8).background(Surface.raised, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.content.duration == 0 || model.timeline.committing)
                .help("Add at the playhead, for \(Int(starter.seconds)) s")
            }
            Text("Added at the playhead with sample words to write over. Ask the agent for anything else; plain text is in Text → Titles.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
