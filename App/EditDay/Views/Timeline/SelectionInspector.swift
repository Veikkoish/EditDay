import EditDayCore
import EditDayPipeline
import SwiftUI

/// The right edge: what is selected, always in the same order. What it is, its own settings, position, sound, fades,
/// animation, then closed groups. Deeper settings are one click away in their panel. With nothing selected, the whole video.
struct InspectorView: View {
    let model: ProjectModel
    /// Snapshot mode: no ScrollView and no AppKit-backed controls (ImageRenderer draws neither).
    var still = false
    /// Fixed playhead, for snapshots.
    var now: Double?

    var body: some View {
        if still { Color.clear.overlay(alignment: .top) { content }.clipped() } else { ScrollView { content } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let target = model.timeline.selected, exists(target) {
                InspectorHeader(model: model, target: target, still: still)
                Divider()
                item(target)
            } else {
                VideoInspector(model: model)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// A caption that was just hidden is still the selection.
    private func exists(_ target: PrecisionTarget) -> Bool {
        switch target {
        case .graphic(let id): model.timeline.blocks.contains { $0.id == id }
        case .caption: model.captionItem(target) != nil
        case .audio(let id): model.content.inputs.project.audioMix?.tracks.contains { $0.id == id } == true
        case .picture(let id): model.content.map.entries.contains { $0.cutID == id }
        }
    }

    @ViewBuilder private func item(_ target: PrecisionTarget) -> some View {
        switch target {
        case .graphic(let id):
            if let block = model.timeline.blocks.first(where: { $0.id == id }) {
                OverlayInspector(model: model, block: block, still: still, now: now).id(id)
            }
        case .caption(let id):
            if let caption = model.captionItem(target) { CaptionInspector(model: model, caption: caption, still: still).id(id) }
        case .audio(let id):
            if let track = model.content.inputs.project.audioMix?.tracks.first(where: { $0.id == id }) {
                AudioInspector(model: model, track: track, still: still, now: now).id(id)
            }
        case .picture(let id):
            PictureInspector(model: model, cutID: id, still: still, now: now).id(id)
        }
    }
}

extension ProjectModel {
    func captionItem(_ target: PrecisionTarget) -> CaptionItem? {
        guard case .caption(let id) = target, let i = content.timeline.captions.firstIndex(where: { $0.id == id }),
              content.captions.indices.contains(i) else { return nil }
        return content.captions[i]
    }
}

/// Nothing is selected: what applies to the whole video.
private struct VideoInspector: View {
    let model: ProjectModel

    var body: some View {
        let mix = model.content.inputs.project.audioMix, loudness = mix?.loudness ?? model.content.inputs.audio.integratedLUFS
        Text("Nothing selected").font(.headline)
        Text("Click anything on the timeline or in the preview to change it here.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        InspectorSection("Background") { BackgroundRow(model: model, range: 0..<Int((model.content.duration * 1000).rounded())) }
        Divider()
        InspectorSection("Captions") { InspectorLink("Style") { model.showCaptionStyle() } }
        Divider()
        InspectorSection("Loudness") {
            HStack {
                Text("\(loudness.formatted(.number.precision(.fractionLength(0...1)))) LUFS").font(.callout.monospacedDigit())
                Spacer()
                InspectorLink("Open in Mixer") { model.panels.show(.mixer) }
            }
        }
        Divider()
        InspectorFold("Layout") { SectionEditor(model: model) }
    }
}

/// A picture, video or animated graphic above the main video.
private struct OverlayInspector: View {
    let model: ProjectModel
    let block: CutawayBlock
    var still: Bool
    var now: Double?

    var body: some View {
        let c = block.cutaway, target = PrecisionTarget.graphic(c.id)
        VStack(alignment: .leading, spacing: 12) {
            if block.shown == nil, c.hidden != true {
                let trackOff = model.timeline.trackState.hidden.contains(c.lane)
                Text("Not shown: \(trackOff ? "its track is hidden" : "another item covers its time").").font(.caption).foregroundStyle(.secondary)
            }
            if c.kind == .motion {
                InspectorSection("Quick settings") {
                    MotionInspector(model: model, cutaway: c, still: still, quick: true)
                    InspectorLink("All settings in Graphics") { model.panels.show(.graphics) }
                }
                Divider()
            } else if let source = model.timeline.blenderSource(target) {
                InspectorLink("Light, zoom and quality in Blender") {
                    model.blender.chosen = source
                    model.panels.show(.blender)
                }
                Divider()
            }
            SplitSection(model: model, cutaway: c, still: still).id("split-" + c.id)
            Divider()
            OverlayTransformEditor(model: model, cutaway: c, still: still).id(c.id)
            Divider()
            if c.kind == .video && c.lane < 0 {
                InspectorSection("Sound") {
                    if still { Text("Include source audio: \(c.includeAudio == true ? "on" : "off")").font(.callout) } else { sourceAudio(c) }
                }
                Divider()
            }
            ClipFadeControls(title: "Fades", value: c.fades, base: model.base, still: still) { fades, base in
                Task {
                    _ = await model.commit { session throws(PipelineError) in
                        try await session.setOverlayFades(id: c.id, fades: fades, expected: base)
                    }
                }
            }
            .id("fades-" + c.id)
            OverlayAnimationSection(model: model, cutaway: c, still: still).id("animation-" + c.id)
            Divider()
            if c.kind != .motion {
                ClipColorRow(model: model, target: .overlay(c.id), grade: c.adjust)
                Divider()
                if c.kind == .video {
                    StabilizeSection(model: model, id: c.id, setting: c.stabilize, still: still)
                    Divider()
                }
                // A mark clicked on the timeline is edited here.
                InspectorFold("Camera and marks", forced: model.timeline.openMark?.clip == c.id) {
                    PictureEditor(model: model, cutaway: c, still: still, now: now).id("picture-" + c.id)
                }
                InspectorFold("Crop") { CropEditor(model: model, cutaway: c, still: still) }
            }
            InspectorFold("Timing") { EdgeControls(timeline: model.timeline, target: target) }
            InspectorFold("Details") { OverlayDetails(model: model, cutaway: c) }
        }
        .foregroundStyle(.primary)
        .disabled(model.timeline.isLocked(target))
    }

    private func sourceAudio(_ c: Cutaway) -> some View {
        Toggle("Include source audio", isOn: Binding(get: { c.includeAudio == true }, set: { enabled in
            let base = model.base
            Task {
                do { try await model.session.setVideoAudio(id: c.id, enabled: enabled, expected: base) }
                catch { model.errorMessage = error.localizedDescription }
            }
        }))
        .help("Mix this clip’s sound with the main audio. Muting the video track silences it.")
    }
}

/// Where it comes from and what it is tied to.
private struct OverlayDetails: View {
    let model: ProjectModel
    let cutaway: Cutaway

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Id", cutaway.id)
            row("Anchors", "\(describe(cutaway.start)) – \(describe(cutaway.end))")
            if let asset = cutaway.asset { row("File", asset) }
            if let source = cutaway.asset.flatMap({ AssetSource.load(for: model.directory.appendingPathComponent($0)) }) {
                row("Source", source.service)
                if let license = source.license { row("Licence", license) }
                if let credit = source.attribution { row("Credit", credit) }
                if let page = source.pageURL ?? source.url { row("Link", page) }
            }
            if cutaway.kind != .motion {
                HStack(spacing: 8) {
                    Button("Swap File…") { model.timeline.chooseSwapFile(cutaway.id) }
                    Button("Find Another…") { model.findAnother(for: cutaway) }
                        .help("Search the web for a picture to put in its place")
                }
                .controlSize(.small).padding(.top, 4)
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            Text(value).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
        }
        .font(.caption)
    }

    private func describe(_ anchor: EditDayCore.Anchor) -> String {
        switch anchor {
        case .word(let i):
            let words = model.content.transcript
            return words.indices.contains(i) ? "\(words[i].text) (\(i))" : "word \(i)"
        case .t(let t): return TimeLabel.format(t)
        }
    }
}

private struct AudioInspector: View {
    let model: ProjectModel
    let track: ProjectAudioTrack
    var still: Bool
    var now: Double?

    var body: some View {
        InspectorSection("Sound") {
            LevelSlider(name: track.name, level: track.level, still: still, base: { model.base }) { level, base in
                edit(base) { $0.level = level }
            }
            HStack(spacing: 8) {
                Button {
                    model.timeline.extractAudio(from: .clip(.audio(track.id)), options: AudioExtractionOptions(clean: true, normalize: true),
                                                title: "Cleaning up audio", done: "Audio cleaned up.")
                } label: { Label("Clean Up & Boost", systemImage: "wand.and.sparkles") }
                .disabled(model.timeline.extractingAudio || track.referenceSource != nil)
                .help("Remove room noise and set a healthy volume")
                Spacer()
                InspectorLink("Open in Mixer") { model.panels.show(.mixer) }
            }
            .controlSize(.small)
        }
        .disabled(model.timeline.committing)
        Divider()
        SpeechSection(model: model, track: track, still: still, edit: edit)
        Divider()
        VolumePointsSection(model: model, track: track, still: still, now: now, edit: edit)
        Divider()
        ClipFadeControls(title: "Fades", value: track.fades, base: model.base, still: still) { fades, base in
            edit(base) { $0.fades = fades.fadeIn == 0 && fades.fadeOut == 0 ? nil : fades }
        }
        Divider()
        InspectorFold("Timing") {
            if track.referenceSource != nil {
                Text("Timing follows the linked camera clip.").font(.caption).foregroundStyle(.secondary)
            } else { EdgeControls(timeline: model.timeline, target: .audio(track.id)) }
        }
        InspectorFold("Details") { MixerTrackDetails(model: model, track: track, fades: false) }
    }

    private func edit(_ base: EditBase, _ change: (inout ProjectAudioTrack) -> Void) {
        model.timeline.changeMix(base: base) { mix in
            if let index = mix.tracks.firstIndex(where: { $0.id == track.id }) { change(&mix.tracks[index]) }
        }
    }
}

private struct CaptionInspector: View {
    let model: ProjectModel
    let caption: CaptionItem
    var still: Bool

    var body: some View {
        let manual = model.content.timeline.captions[caption.id].isManual
        InspectorSection("Words") {
            if still { StillField(text: model.editedText(caption)) } else { CaptionWordsField(model: model, caption: caption) }
            if model.content.shownTranslation != nil {
                Text(caption.text).font(.caption).foregroundStyle(.secondary).help("What is said")
            } else { CaptionKeywordChips(model: model, caption: caption) }
            if !manual && caption.card >= 0 {
                HStack(spacing: 8) {
                    Button("Merge with Next") { model.timeline.mergeWithNext(card: caption.card) }
                        .disabled(caption.card + 1 >= model.content.inputs.detailed.cards.count)
                        .help(caption.overridden ? "Joins the next caption to this one. Your changed words are lost." : "Joins the next caption to this one")
                    if caption.overridden {
                        Button("Reset Words") { model.setCaption(model.captionTarget(caption), text: nil) }
                            .help("Generated: \(caption.originalText)")
                    }
                }
                .controlSize(.small)
            }
        }
        .disabled(model.timeline.committing)
        Divider()
        InspectorLink("Style of all captions in Text") { model.showCaptionStyle() }
        Divider()
        InspectorFold("Timing") { EdgeControls(timeline: model.timeline, target: .caption(model.content.timeline.captions[caption.id].id)) }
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
                    Text("\(end - start) frames").foregroundStyle(.secondary)
                    Spacer()
                    Button("Split  ⌘B") { timeline.split() }
                }
                edge(.start, frame: start)
                edge(.end, frame: end)
            }
            .controlSize(.small).font(.system(size: 11).monospacedDigit())
            .disabled(timeline.committing)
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
}
