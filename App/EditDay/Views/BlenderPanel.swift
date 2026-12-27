import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// The Blender panel: the 3D shots of the project. Settings are tried on one frame first; only a render changes the video.
struct BlenderPanel: View {
    let model: ProjectModel
    let shots: BlenderPanelModel
    var still = false

    private enum Quality: String, CaseIterable, Identifiable {
        case clay, draft, medium, final
        var id: String { rawValue }
    }
    private enum Background: String, CaseIterable, Identifiable {
        case dark, transparent, file
        var id: String { rawValue }
    }

    private var project: Project { model.content.inputs.project }
    private var sources: [Source] { project.sources.filter { $0.blender != nil } }
    private var chosen: Source? { sources.first { $0.id == shots.chosen } }

    var body: some View {
        Group {
            if still { content } else { ScrollView { content } }
        }
        .onAppear { follow() }
        .onChange(of: model.timeline.selected) { follow() }
    }

    /// Selecting a clip of a shot on the timeline shows that shot.
    private func follow() {
        if let source = model.timeline.selected.flatMap(model.timeline.blenderSource) { shots.chosen = source }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sources.isEmpty {
                EmptyHint(text: "No Blender shots yet. Ask the agent for one, such as “show the coils in 3D”.")
                Button("Ask the Agent") { model.panels.show(.agent) }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8, alignment: .top)], spacing: 8) {
                    ForEach(sources, id: \.id) { source in
                        ClipCard(model: model, cutaway: nil, file: model.directory.appendingPathComponent(source.path), title: title(source),
                                 detail: source.blender?.quality ?? "", selected: source.id == shots.chosen) { choose(source) }
                    }
                }
                Divider()
                if let chosen, let recipe = chosen.blender { shot(chosen, recipe) } else {
                    Text("Choose a shot to change it.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ source: Source) -> String {
        clip(source)?.title ?? source.blender.map { ($0.blend as NSString).lastPathComponent }.map { ($0 as NSString).deletingPathExtension } ?? source.id
    }

    private func clip(_ source: Source) -> Cutaway? { project.cutaways.first { $0.asset == source.path } }

    private func choose(_ source: Source) {
        if let clip = clip(source) { model.timeline.select(.graphic(clip.id)) } else {
            model.timeline.select(TimelineBuilder.effectiveCuts(project).first { $0.source == source.id }.map { .picture($0.id) })
        }
        shots.chosen = source.id
    }

    @ViewBuilder private func shot(_ source: Source, _ recipe: BlenderRecipe) -> some View {
        let id = source.id, values = shots.draft(id).values(recipe), busy = BlenderJobsModel.shared.isRendering(in: model.directory)
        let locked = clip(source).map { model.timeline.isLocked(.graphic($0.id)) } ?? false
        Text(title(source)).font(.headline).lineLimit(1)
        frame(source, recipe, values)
        VStack(alignment: .leading, spacing: 8) {
            row("Quality") {
                SegmentedBar(options: Quality.allCases, selection: Binding { Quality(rawValue: values.quality) ?? .draft } set: { picked in
                    // Each quality has its own number of samples.
                    shots.change(id) { ($0.quality, $0.samples) = (picked.rawValue, nil) }
                }, label: { $0.rawValue.capitalized }, horizontalPadding: 8)
            }
            if values.quality != "clay" {
                let steps = [1, 2, 4, 8, 16, 32, 64, 128, 256], place = steps.lastIndex { $0 <= values.samples } ?? 0
                slider("Samples", Double(place), 0...Double(steps.count - 1), "\(values.samples)") { value in
                    shots.change(id) { $0.samples = steps[min(steps.count - 1, max(0, Int(value.rounded())))] }
                }
                .help("More samples give smoother shadows and take longer")
            }
            slider("Light", values.light, 0...max(4, values.light), values.light.formatted(.number.precision(.fractionLength(1)))) { value in
                shots.change(id) { $0.light = (value * 10).rounded() / 10 }
            }
            slider("Zoom", values.zoom, 0.5...max(4, values.zoom), "\(values.zoom.formatted(.number.precision(.fractionLength(1))))×") { value in
                shots.change(id) { $0.zoom = (value * 10).rounded() / 10 }
            }
            row("Background") {
                SegmentedBar(options: Background.allCases, selection: Binding { Background(rawValue: values.background) ?? .dark } set: { picked in
                    shots.change(id) { $0.background = picked.rawValue }
                }, label: { $0.rawValue.capitalized }, horizontalPadding: 8)
            }
        }
        HStack(spacing: 8) {
            Button("Render \(values.quality.capitalized)") { shots.render(id, recipe: recipe, project: model) }
                .buttonStyle(.borderedProminent)
                .disabled(busy || locked)
                .help("Renders the whole shot and puts it in the video. One undo step.")
            Button("Open in Blender") { NSWorkspace.shared.open(BlenderShots(projectDir: model.directory, paths: EditDayPaths()).model(of: recipe)) }
            if shots.draft(id) != BlenderShotDraft() { Button("Reset") { shots.reset(id) }.buttonStyle(.link).help("Back to the settings in the video") }
        }
        if locked { Text("Its track is locked.").font(.caption).foregroundStyle(.secondary) }
        if busy { Text("A Blender render of this project is going on; see the top bar.").font(.caption).foregroundStyle(.secondary) }
        if let made = shots.previews[id], made.values == values {
            Text("The whole shot takes at most \(length(shots.draft(id).longest(recipe, fps: project.format.fps, frameSeconds: made.seconds))).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func frame(_ source: Source, _ recipe: BlenderRecipe, _ values: BlenderShotDraft.Values) -> some View {
        let id = source.id, made = shots.previews[id], making = shots.making == id, time = shots.time(id, recipe)
        ZStack {
            Color(white: 0.1)
            if let made { Image(decorative: made.image, scale: 1).resizable().scaledToFit().opacity(made.values == values ? 1 : 0.5) } else {
                ClipThumbnail(file: model.directory.appendingPathComponent(source.path))
            }
            if making { ProgressView().controlSize(.small) }
        }
        .frame(height: 280).clipShape(RoundedRectangle(cornerRadius: 8))
        Text(caption(made, values)).font(.caption).foregroundStyle(.secondary)
        HStack(spacing: 8) {
            InspectorSlider(title: TimeLabel.format(time), value: time, range: 0...max(0.1, recipe.duration), text: TimeLabel.format(recipe.duration),
                            still: still, change: { shots.setTime(id, $0) }, end: {})
            if making { Button("Cancel") { shots.cancelFrame() } } else {
                Button("Preview This Frame") { shots.makeFrame(id, recipe: recipe, project: model) }.fixedSize()
                    .help("Makes only this frame with the settings below. Changes nothing in the video.")
            }
        }
        .controlSize(.small)
    }

    private func caption(_ made: BlenderPanelModel.Preview?, _ values: BlenderShotDraft.Values) -> String {
        guard let made else { return "The shot as it is in the video" }
        guard made.values == values else { return "Made with earlier settings" }
        return "Frame at \(TimeLabel.format(made.time)), made in \(made.seconds.formatted(.number.precision(.fractionLength(1)))) s"
    }

    private func length(_ seconds: Double) -> String { seconds < 90 ? "\(Int(seconds.rounded(.up))) s" : "\(Int((seconds / 60).rounded(.up))) min" }

    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.caption).frame(width: 72, alignment: .leading)
            control()
        }
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ text: String, _ change: @escaping (Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, text: text, still: still, labelWidth: 72, change: change, end: {})
    }
}
