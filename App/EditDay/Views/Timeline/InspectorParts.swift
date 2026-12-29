import EditDayCore
import EditDayPipeline
import SwiftUI

/// What is selected and what can be done to all of it: hide, lock its track, delete. The same row for every item.
struct InspectorHeader: View {
    let model: ProjectModel
    let target: PrecisionTarget
    var still = false

    private var timeline: TimelineModel { model.timeline }

    var body: some View {
        let count = timeline.selection.count, off = timeline.isOff(target), locked = timeline.isLocked(target)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                name.frame(maxWidth: .infinity, alignment: .leading)
                IconButton(offSymbol(off), help: offHelp(off)) { timeline.toggleOff(target) }.disabled(locked)
                if case .graphic(let id) = target {
                    let lane = timeline.lane(id)
                    IconButton(locked ? "lock" : "lock.open", help: "\(locked ? "Unlock" : "Lock") track \(TimelineModel.laneName(lane))") {
                        timeline.toggleTrackLock(lane, keepSelection: true)
                    }
                }
                IconButton("trash", help: count > 1 ? "Delete the \(count) selected items (⌫)" : "Delete (⌫)") { timeline.deleteSelection() }.disabled(locked)
            }
            Text(detail(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .disabled(timeline.committing)
    }

    @ViewBuilder private var name: some View {
        switch target {
        case .graphic(let id):
            if let cutaway = model.content.inputs.project.cutaways.first(where: { $0.id == id }) {
                OverlayNameField(model: model, cutaway: cutaway, still: still).id("name-" + id)
            }
        case .picture: title(model.content.map.entries.first { $0.cutID == id }.map(file) ?? "Clip", "film")
        case .audio(let id): title(model.content.inputs.project.audioMix?.tracks.first { $0.id == id }?.name ?? "Audio", "waveform")
        case .caption: title(caption.map { "“\($0.text)”" } ?? "Caption", "captions.bubble")
        }
    }

    private var id: String { if case .picture(let id) = target { id } else { "" } }

    private func file(_ entry: TimelineMap.Entry) -> String {
        let source = model.content.inputs.project.sources.first { $0.id == entry.sourceId }
        return source.map { ($0.path as NSString).lastPathComponent } ?? entry.sourceId
    }

    private var caption: CaptionItem? { model.captionItem(target) }

    private func title(_ text: String, _ symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
            Text(text).lineLimit(1).truncationMode(.middle).help(text)
        }
        .font(.headline)
    }

    private func detail(_ count: Int) -> String {
        var parts = [kind]
        if let range = timeline.range(of: target) { parts.append("\(TimeLabel.format(range.lowerBound)) – \(TimeLabel.format(range.upperBound))") }
        if count > 1 { parts.append("\(count) selected") }
        return parts.joined(separator: " · ")
    }

    private var kind: String {
        switch target {
        case .picture(let id): return timeline.isFrozen(id) ? "Freeze frame" : "Video clip"
        case .audio(let id):
            let row = timeline.audioRows.firstIndex { $0.contains { $0.id == id } }
            return row.map { "Audio · A\($0 + 2)" } ?? "Audio"
        case .caption: return "Caption"
        case .graphic(let id):
            guard let cutaway = model.content.inputs.project.cutaways.first(where: { $0.id == id }) else { return "Graphic" }
            if timeline.blenderSource(.graphic(id)) != nil { return "Blender shot" }
            return switch cutaway.kind {
            case .motion: "Graphic"
            case .video: "Video overlay"
            default: "Picture"
            }
        }
    }

    private func offSymbol(_ off: Bool) -> String {
        if case .audio = target { return off ? "speaker.slash" : "speaker.wave.2" }
        return off ? "eye.slash" : "eye"
    }

    private func offHelp(_ off: Bool) -> String {
        if case .audio = target { return off ? "Unmute" : "Mute" }
        return off ? "Show" : "Hide"
    }
}

/// A titled group of settings.
struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.weight(.semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EnvironmentValues {
    /// Snapshots show what is inside the closed groups.
    @Entry var snapshotFoldsOpen = false
}

/// A group that is closed until asked for. The app remembers which ones are open.
struct InspectorFold<Content: View>: View {
    let title: String
    /// Open regardless, e.g. for a mark clicked on the timeline.
    var forced = false
    @ViewBuilder let content: () -> Content
    @State private var stored: Bool
    private var key: String { "inspectorOpen" + title.filter(\.isLetter) }
    @Environment(\.snapshotFoldsOpen) private var allOpen

    init(_ title: String, forced: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.forced = forced; self.content = content
        _stored = State(initialValue: UserDefaults.standard.bool(forKey: "inspectorOpen" + title.filter(\.isLetter)))
    }

    var body: some View {
        let open = stored || forced || allOpen
        VStack(alignment: .leading, spacing: 8) {
            Button {
                stored = !open
                UserDefaults.standard.set(stored, forKey: key)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary).frame(width: 12)
                    Text(title).font(.callout)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title).accessibilityValue(open ? "open" : "closed")
            if open { content() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Goes to the panel with the rest of the settings.
struct InspectorLink: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        Button(action: action) { Text("\(title) →").font(.callout).foregroundStyle(Surface.accent).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }
}

/// As recorded or cut out, for a stretch of the video.
struct BackgroundRow: View {
    let model: ProjectModel
    let range: Range<Int>

    private enum Choice: String, Identifiable {
        case recorded = "As recorded", cutout = "Cutout", other
        var id: String { rawValue }
    }

    var body: some View {
        let state = model.content.background(range)
        let choice: Choice = switch state { case .recorded: .recorded; case .cutout: .cutout; case .hidden, .mixed: .other }
        VStack(alignment: .leading, spacing: 8) {
            SegmentedBar(options: [Choice.recorded, .cutout], selection: Binding { choice } set: { picked in
                if picked != choice { model.setBackground(cutout: picked == .cutout, range) }
            }, label: { $0.rawValue })
            .disabled(range.isEmpty || model.timeline.committing)
            if state == .hidden { note("The picture is hidden here; see Layout.") }
            if state == .mixed { note("Parts of it differ; see Layout.") }
            CutoutStatus(model: model)
        }
        .controlSize(.small)
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

/// A name with a small switch at the right.
struct InspectorSwitch: View {
    let name: String
    let isOn: Bool
    let enabled: Bool
    let still: Bool
    let set: (Bool) -> Void

    init(_ name: String, isOn: Bool, enabled: Bool = true, still: Bool = false, set: @escaping (Bool) -> Void) {
        self.name = name; self.isOn = isOn; self.enabled = enabled; self.still = still; self.set = set
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.caption)
            Spacer()
            if still {
                // AppKit's switch does not draw in snapshots.
                Capsule().fill(isOn ? Surface.accent : Color.secondary.opacity(0.4)).frame(width: 26, height: 15)
                    .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).padding(2) }
                    .opacity(enabled ? 1 : 0.4)
            } else {
                Toggle(name, isOn: Binding(get: { isOn }, set: { set($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(!enabled).accessibilityLabel(name)
            }
        }
    }
}

/// The words of one caption, saved with Return or by leaving the field. Empty hides the caption.
struct CaptionWordsField: View {
    let model: ProjectModel
    let caption: CaptionItem
    @State private var draft = ""
    /// Captured when editing starts.
    @State private var target: CaptionTarget?
    @State private var submitting = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(model.captionPrompt, text: $draft, axis: .vertical)
            .textFieldStyle(.roundedBorder).lineLimit(1...4)
            .focused($focused)
            .disabled(submitting)
            .accessibilityLabel("Caption words")
            .onAppear { draft = shown }
            .onChange(of: shown) { if !focused { draft = shown } }
            .onChange(of: focused) { _, now in
                if now { target = model.editTarget(caption) } else { leave() }
            }
            .onChange(of: model.base) {
                // An unrelated edit may advance the project while these words are unchanged.
                if let refreshed = model.editTarget(caption), let old = target, refreshed.wordsDigest == old.wordsDigest, refreshed.translation == old.translation,
                   refreshed.start == old.start, refreshed.end == old.end { target = refreshed }
            }
            .onSubmit { save(submitted: true) }
            .onExitCommand { draft = shown; focused = false }
            .onDisappear { leave() }
    }

    /// Leaving never hides a caption by accident.
    private func leave() { if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = shown } else { save() } }

    private var shown: String { model.editedText(caption) }

    private func save(submitted: Bool = false) {
        guard !model.isUnchanged(draft, caption, submitted: submitted), !submitting, let started = target else { return }
        submitting = true
        Task {
            _ = await model.submitCaption(started, text: draft)
            submitting = false
            target = focused ? model.editTarget(caption) : nil
        }
    }
}
