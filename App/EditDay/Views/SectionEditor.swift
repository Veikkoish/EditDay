import EditDayCore
import SwiftUI

/// Follow the playhead until the first edit. A draft stays pinned while scrubbing and applies itself shortly
/// after the last change (when valid), so there is no Apply button.
struct SectionEditor: View {
    let model: ProjectModel
    @State private var draft: CompositionSection?
    @State private var pending: Task<Void, Never>?

    private var duration: Int { Int((model.content.duration * 1000).rounded()) }

    private var current: CompositionSection? {
        let t = min(Int((model.playback.time * 1000).rounded()), duration - 1)
        if let section = model.content.timeline.compositionSection(atMs: t) { return section }
        guard let clip = model.content.map.entries.first(where: {
            Int(($0.outputStart * 1000).rounded()) <= t && t < Int(($0.outputEnd * 1000).rounded())
        }) else { return nil }
        return CompositionSection(startMs: Int((clip.outputStart * 1000).rounded()),
                                  endMs: Int((clip.outputEnd * 1000).rounded()), mode: .video)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Composition").font(.headline)
                Spacer()
                Menu("Section") {
                    Button("Follow playhead") { draft = nil }
                    ForEach(model.content.timeline.compositionSections, id: \.startMs) { section in
                        Button("\(range(section)) · \(section.mode.rawValue)") {
                            model.playback.seek(to: Double(section.startMs) / 1000)
                            draft = section
                        }
                    }
                }
                .fixedSize()
            }
            if let value = draft ?? current {
                controls(Binding(get: { draft ?? value }, set: { draft = $0 }))
            } else {
                Text("Import footage to edit a section.")
            }
            CutoutStatus(model: model)
        }
        .controlSize(.small)
        .padding(12)
        .onChange(of: model.version) { pending?.cancel(); draft = nil }
        .onChange(of: draft) { _, value in schedule(value) }
        .onDisappear { pending?.cancel() }
    }

    /// Applies `value` after 0.6 s without further edits, if it is valid and not already what the project has.
    private func schedule(_ value: CompositionSection?) {
        pending?.cancel()
        guard let value else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, value.isValid(durationMs: duration),
                  value != current, !model.content.timeline.compositionSections.contains(value) else { return }
            model.applySection(value)
        }
    }

    private func range(_ section: CompositionSection) -> String {
        String(format: "%.3f – %.3f s", Double(section.startMs) / 1000, Double(section.endMs) / 1000)
    }

    @ViewBuilder private func controls(_ section: Binding<CompositionSection>) -> some View {
        let value = section.wrappedValue
        let valid = value.isValid(durationMs: duration)
        HStack {
            Text("Start (ms)")
            TextField("Start", value: section.startMs, format: .number.grouping(.never))
            Text("End")
            TextField("End", value: section.endMs, format: .number.grouping(.never))
        }
        HStack {
            let time = min(Int((model.playback.time * 1000).rounded()), duration)
            Button("Start here") { section.startMs.wrappedValue = time }.disabled(time >= value.endMs)
            Button("End here") { section.endMs.wrappedValue = time }.disabled(time <= value.startMs)
        }
        Picker("Mode", selection: section.mode) {
            Text("Video").tag(CompositionSection.Mode.video)
            Text("Cutout").tag(CompositionSection.Mode.cutout)
            Text("Hidden").tag(CompositionSection.Mode.hidden)
        }
        .pickerStyle(.segmented).labelsHidden()
        .onChange(of: value.mode) {
            if section.wrappedValue.mode != .cutout { section.graphicsBehind.wrappedValue = false }
        }
        if value.mode != .hidden {
            if value.mode == .video {
                Text("Moves the entire video. Use Cutout to place graphics behind the speaker.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            adjustment("X", section.centerX, 0...1)
            adjustment("Y", section.centerY, 0...1)
            adjustment("Scale", section.scale, 0.05...3)
        }
        HStack {
            ColorPicker("Background", selection: Binding(get: {
                let rgb = UInt32(value.colorHex.dropFirst(), radix: 16) ?? 0
                return Color(.sRGB, red: Double(rgb >> 16 & 255) / 255,
                             green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
            }, set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                let bytes = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
                    Int((min(1, max(0, $0)) * 255).rounded())
                }
                section.colorHex.wrappedValue = String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
            }), supportsOpacity: false)
            TextField("#RRGGBB", text: section.colorHex).frame(width: 84)
            Spacer()
        }
        if value.mode == .cutout {
            Toggle("Graphics behind speaker", isOn: section.graphicsBehind)
        }
        if valid {
            Text("Range  \(range(value))").monospacedDigit().font(.caption)
        } else {
            Text("Check the range, placement and #RRGGBB color.").font(.caption).foregroundStyle(.orange)
        }
        HStack {
            Button("Reset range") {
                model.clearSection(startMs: value.startMs, endMs: value.endMs)
            }
            .disabled(value.startMs < 0 || value.endMs > duration || value.endMs <= value.startMs)
        }
    }

    private func adjustment(_ name: String, _ binding: Binding<Double>, _ bounds: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).frame(width: 36, alignment: .leading)
            Slider(value: binding, in: bounds, step: 0.01)
            TextField(name, value: binding, format: .number.precision(.fractionLength(2)))
                .frame(width: 50)
        }
    }
}

/// Shown in the inspector for selected video clips.
struct CutoutWholeVideoButton: View {
    let model: ProjectModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Apply Cutout to Whole Video") { model.cutoutWholeVideo() }
                .disabled(model.content.duration == 0 || model.preparingSectionMattes)
        }
    }
}

/// How the cutout is coming along, with a way to stop it or to start it again.
struct CutoutStatus: View {
    let model: ProjectModel

    var body: some View {
        if model.preparingSectionMattes {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Preparing cutout…")
                Spacer(minLength: 0)
                Button("Cancel") { model.stopCutout() }.uiTestID("cutout-cancel")
            }
        } else if model.cutoutPaused {
            Text("The cutout is not prepared, so the preview shows the whole picture. An export prepares it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Prepare Cutout") { model.prepareCutout() }.uiTestID("cutout-prepare")
        }
        if let message = model.sectionMatteError {
            Text(message).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
