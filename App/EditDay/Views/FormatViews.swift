import EditDayCore
import EditDayPipeline
import SwiftUI

/// The four shapes as small frames with their names.
struct ShapePicker: View {
    @Binding var selection: CanvasShape?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(CanvasShape.allCases, id: \.self) { ShapeTile(shape: $0, selected: $0 == selection, action: choose) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shape")
    }

    private func choose(_ shape: CanvasShape) { selection = shape }
}

private struct ShapeTile: View {
    let shape: CanvasShape
    let selected: Bool
    let action: (CanvasShape) -> Void
    @State private var hovering = false

    var body: some View {
        let size = shape.size, scale = 32 / Double(max(size.width, size.height))
        Button { action(shape) } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(selected ? Surface.accent : Color.secondary, lineWidth: 1.5)
                    .frame(width: Double(size.width) * scale, height: Double(size.height) * scale)
                    .frame(width: 32, height: 32)
                Text(shape.rawValue).font(.callout.monospacedDigit())
                Text(shape.name).font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(selected ? Surface.accent.opacity(0.15) : Color.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text(verbatim: "\(shape.name), \(size.width) × \(size.height)"))
        .accessibilityLabel("\(shape.name) \(shape.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Frames per second.
struct RatePicker: View {
    @Binding var selection: FrameRate

    var body: some View {
        Picker("Frames per second", selection: $selection) {
            ForEach(FrameRate.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .font(.callout)
    }
}

/// Asks for the name, shape and rate of a new project.
struct NewProjectSheet: View {
    let create: (String, FormatEdit, SpeechLanguage) -> Void
    var paths = EditDayPaths()
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var shape: CanvasShape? = .vertical
    @State private var rate = FrameRate.fps30
    /// Nil until chosen: the default of new projects.
    @State private var language: SpeechLanguage?
    @FocusState private var focused: Bool

    private var spoken: SpeechLanguage { language ?? SpeechLanguage(stored: (try? Config.load(paths: paths))?.speechLanguage) }
    private var ready: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Project").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            VStack(alignment: .leading, spacing: 8) {
                Text("Shape").font(.callout)
                ShapePicker(selection: $shape)
            }
            VStack(alignment: .leading, spacing: 8) {
                RatePicker(selection: $rate)
                LanguagePicker(title: "Spoken language", selection: spoken, paths: paths) { language = $0 }
                Text("You can change these later.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    create(name, FormatEdit(shape: shape, rate: rate), spoken)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
            }
        }
        .padding(16)
        .frame(width: 400)
        .onAppear { focused = true }
    }
}

/// The shape and rate on the corner of the preview; opens the format popover.
struct FormatButton: View {
    let format: EditDayCore.Format
    var model: ProjectModel?
    @State private var open = false

    static func title(_ format: EditDayCore.Format) -> String {
        (format.shape?.rawValue ?? "\(format.width) × \(format.height)") + " · " + format.fps.formatted()
    }

    var body: some View {
        Button { open = true } label: {
            Text(Self.title(format)).font(.caption.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .help("Shape and frame rate of the video")
        .accessibilityLabel("Shape and frame rate, \(Self.title(format))")
        .accessibilityIdentifier("project-format")
        .popover(isPresented: $open) { if let model { FormatPopover(model: model, close: { open = false }) } }
    }
}

/// Changes the shape and rate of the project, after saying what that does.
struct FormatPopover: View {
    let model: ProjectModel
    var close: () -> Void = {}
    @State var picked: CanvasShape?
    @State var pickedRate: FrameRate?
    @State private var saving = false

    private var format: EditDayCore.Format { model.content.inputs.project.format }

    var body: some View {
        let shape = picked ?? format.shape, rate = pickedRate ?? format.rate
        let edit = FormatEdit(shape: shape == format.shape ? nil : shape, rate: rate == format.rate ? nil : rate)
        let project = model.content.inputs.project, footage = AgentEdits.offer(project)
        VStack(alignment: .leading, spacing: 16) {
            Text("Format").font(.headline)
            ShapePicker(selection: Binding { shape } set: { picked = $0 })
            VStack(alignment: .leading, spacing: 8) {
                RatePicker(selection: Binding { rate ?? .fps30 } set: { pickedRate = $0 })
                if let footage, footage != rate {
                    HStack(spacing: 8) {
                        Text("The footage is \(footage.title) fps.").font(.caption).foregroundStyle(.secondary)
                        Button("Use \(footage.title)") { pickedRate = footage }.controlSize(.small)
                    }
                }
            }
            if edit != FormatEdit() {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ProjectSession.changing(model.content, edit).change.lines(for: edit, footage: project.footageRate), id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("One undo step.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Change to \(FormatButton.title(edit.applied(to: format)))") {
                        saving = true
                        Task {
                            await model.setFormat(edit)
                            saving = false
                            close()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || model.timeline.committing)
                }
            } else {
                Text(verbatim: "\(format.width) × \(format.height)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

extension ProjectModel {
    /// One undo step; the graphics are drawn again after it.
    func setFormat(_ edit: FormatEdit) async {
        playback.pause()
        let base = base, change = ProjectSession.changing(content, edit).change
        guard await commit({ session throws(PipelineError) in try await session.setFormat(edit, expected: base).snapshot }) else { return }
        timeline.render(ids: change.redrawn + change.fitted)
        statusLine = "The video is \(FormatButton.title(content.inputs.project.format)) now"
    }
}
