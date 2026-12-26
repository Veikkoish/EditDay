import EditDayCore
import EditDayPipeline
import SwiftUI

/// Inspector for the timeline selection: a cutaway (source, crop or motion values) or a caption card.
struct SelectionInspector: View {
    let model: ProjectModel
    /// Snapshot mode: no ScrollView and no AppKit-backed controls (ImageRenderer draws neither).
    var still = false
    /// Fixed playhead, for snapshots.
    var now: Double?

    var body: some View {
        if still {
            Color.clear.overlay(alignment: .top) { content }.clipped()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let target = model.timeline.selected {
                        EdgeControls(timeline: model.timeline, target: target)
                        Divider()
                        content
                    }
                    SectionEditor(model: model)
                    if model.timeline.selected == nil { hint }
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.timeline.selected {
        case .graphic(let id):
            if let block = model.timeline.blocks.first(where: { $0.id == id }) {
                CutawayInspector(model: model, block: block, still: still, now: now).id(id)
            } else {
                hint
            }
        case .caption(let id):
            if let i = model.content.timeline.captions.firstIndex(where: { $0.id == id }),
               model.content.captions.indices.contains(i) {
                CardInspector(model: model, item: model.content.captions[i])
            }
        case .audio(let id):
            if let track = model.content.inputs.project.audioMix?.tracks.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(track.name, systemImage: "waveform").font(.headline)
                    TrackLevelControl(model: model, track: track)
                    Button {
                        model.timeline.extractAudio(from: .clip(.audio(id)), options: AudioExtractionOptions(clean: true, normalize: true),
                                                    title: "Cleaning up audio", done: "Audio cleaned up.")
                    } label: { Label("Clean Up & Boost", systemImage: "wand.and.sparkles") }
                    .disabled(model.timeline.extractingAudio || track.referenceSource != nil)
                    .help("Remove room noise and set a healthy volume")
                    if let credit = track.attribution, !credit.isEmpty { Text(credit).font(.caption).textSelection(.enabled) }
                    if track.referenceSource != nil {
                        Text("Timing follows the linked camera clip.").foregroundStyle(.secondary)
                    }
                    ClipFadeControls(title: "Audio fades", value: track.fades, base: model.base) { fades, base in
                        var mix = model.content.inputs.project.audioMix ?? ProjectAudio()
                        guard let index = mix.tracks.firstIndex(where: { $0.id == id }) else { return }
                        mix.tracks[index].fades = fades.fadeIn == 0 && fades.fadeOut == 0 ? nil : fades
                        let value = mix
                        model.timeline.commit { session throws(PipelineError) in
                            try await session.setAudioMix(value, expected: base)
                        }
                    }
                }
                .padding(12)
            } else { hint }
        case .picture(let id):
            PictureInspector(model: model, cutID: id, still: still, now: now).id(id)
        case nil:
            hint
        }
    }

    private var hint: some View { Color.clear }
}

struct CutawayInspector: View {
    let model: ProjectModel
    let block: CutawayBlock
    var still: Bool
    /// Fixed playhead, for snapshots.
    var now: Double?

    var body: some View {
        let c = block.cutaway
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                OverlayNameField(model: model, cutaway: c, still: still).id("name-" + c.id)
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
            if c.kind == .video && c.lane < 0 {
                Toggle("Include source audio", isOn: Binding(get: { c.includeAudio == true }, set: { enabled in
                    let base = model.base
                    Task {
                        do { try await model.session.setVideoAudio(id: c.id, enabled: enabled, expected: base) }
                        catch { model.errorMessage = error.localizedDescription }
                    }
                }))
                .help("Mix this clip’s sound with the main audio. Muting the video track silences it.")
            }
            Divider()
            OverlayTransformEditor(model: model, cutaway: c, still: still).id(c.id)
            ClipFadeControls(title: "Picture fades", value: c.fades, base: model.base, still: still) { fades, base in
                Task {
                    _ = await model.commit { session throws(PipelineError) in
                        try await session.setOverlayFades(id: c.id, fades: fades, expected: base)
                    }
                }
            }.id("fades-" + c.id)
            Divider()
            if c.kind == .motion {
                MotionInspector(model: model, cutaway: c, still: still)
            } else {
                PictureEditor(model: model, cutaway: c, still: still, now: now).id("picture-" + c.id)
                Divider()
                CropEditor(model: model, cutaway: c, still: still)
                Divider()
                if c.kind == .video {
                    StabilizeSection(model: model, id: c.id, setting: c.stabilize, still: still)
                    Divider()
                }
                ClipColorRow(model: model, grade: c.adjust)
                Divider()
                HStack(spacing: 16) {
                    Button("Swap File…") { model.timeline.chooseSwapFile(c.id) }
                    Button("Find Another…") { model.findAnother(for: c) }
                        .help("Search the web for a picture to put in its place")
                }
            }
            if c.kind == .video {
                Divider()
                CutoutWholeVideoButton(model: model)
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
        asset.flatMap { AssetSource.load(for: model.directory.appendingPathComponent($0)) }
    }
}

/// The overlay's name, edited in place. Return or leaving the field saves it.
private struct OverlayNameField: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still: Bool
    @State private var draft = ""
    /// State the edit started on (focus gained).
    @State private var base: EditBase?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: CutawayBlockView.icon(cutaway.kind.rawValue))
            if still {
                Text(cutaway.title).lineLimit(1)
            } else {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { focused = false }
                    .onExitCommand { draft = cutaway.title; focused = false }
                    .onChange(of: focused) { _, now in
                        if now { base = model.base } else { save() }
                    }
                    .help("Rename on the timeline")
                    .accessibilityLabel("Overlay name")
            }
        }
        .font(.headline)
        .onAppear { draft = cutaway.title }
        .onChange(of: cutaway.title) { _, title in if !focused { draft = title } }
    }

    private func save() {
        guard let started = base else { return }
        base = nil
        guard draft != cutaway.title else { return }
        model.timeline.rename(cutaway.id, to: draft, base: started)
        if Cutaway.cleanName(draft) == nil { draft = cutaway.title }
    }
}

struct CardInspector: View {
    let model: ProjectModel
    let item: CaptionItem

    var body: some View {
        let manual = model.content.timeline.captions[item.id].isManual
        VStack(alignment: .leading, spacing: 10) {
            Label(item.text, systemImage: "captions.bubble").font(.headline)
            Button("Edit Text") {
                model.bottomTab = .captions
                model.editingCaption = item.id
            }
            if !manual && item.card >= 0 {
                Button("Merge with Next") { model.timeline.mergeWithNext(card: item.card) }
                    .disabled(item.card + 1 >= model.content.inputs.detailed.cards.count)
                if item.overridden {
                    Text("Merging clears the text override.").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .disabled(model.timeline.committing)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Frame numbers use an exclusive end so adjacent clips share exactly one boundary.
struct EdgeControls: View {
    let timeline: TimelineModel
    let target: PrecisionTarget

    var body: some View {
        if let range = timeline.range(of: target) {
            let start = timeline.frames.frame(at: range.lowerBound)
            let end = timeline.frames.frame(at: range.upperBound)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Timing").font(.headline)
                    Spacer()
                    Text("\(end - start) frames").foregroundStyle(.secondary)
                }
                edge(.start, frame: start)
                edge(.end, frame: end)
                HStack {
                    Button("Split  ⌘B") { timeline.split() }
                    Spacer()
                    Button(deleteTitle, role: .destructive) { timeline.deleteSelection() }
                }
            }
            .controlSize(.small).font(.system(size: 11).monospacedDigit())
            .disabled(timeline.committing).padding(12)
        }
    }

    private func edge(_ edge: PrecisionEdge, frame: Int) -> some View {
        let start = edge == .start
        return HStack(spacing: 5) {
            Text(start ? "Start" : "End").frame(width: 32, alignment: .leading)
            Button("F \(frame)") { timeline.seekFrame(frame) }.buttonStyle(.plain)
                .help(start ? "Go to first frame" : "Go to exclusive end")
            Spacer()
            Button("−1") { timeline.trim(edge, by: -1) }.help("Move edge one frame earlier")
            Button("+1") { timeline.trim(edge, by: 1) }.help("Move edge one frame later")
            Button("Here") { timeline.trim(edge) }.help(start ? "Trim start to playhead (⌥[)" : "Trim end to playhead (⌥])")
        }
    }

    private var deleteTitle: String {
        if case .picture = target { return "Ripple Delete" }
        return "Delete"
    }
}
