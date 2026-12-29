import EditDayCore
import EditDayPipeline
import SwiftUI

/// "Save as Style…": what this video says about how it was edited, and a name for it.
struct SaveStyleSheet: View {
    let model: StylesModel
    @State var name = ""
    @State var asDefault = false
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save as Style").font(.headline)
                Text("Keeps how this video is edited, to edit others the same way. No clips, words or media.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name, prompt: Text("My style")).textFieldStyle(.roundedBorder).labelsHidden().onSubmit(save)
            if let draft = model.draft {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(StylePart.allCases, id: \.self) { StylePartText(part: $0, text: draft.summary($0) ?? "Not clear in this video", said: draft.summary($0) != nil) }
                }
            } else {
                Text("Reading the edit").font(.callout).foregroundStyle(.secondary)
            }
            Toggle("Use as my default style", isOn: $asDefault)
            StyleProblem(text: model.problem)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.existing(trimmed) == nil ? "Save" : "Replace", action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .padding(16).frame(width: 440)
        .onAppear { asDefault = model.styles.isEmpty }
        .uiTestID("save-style-sheet")
    }

    private var ready: Bool { !trimmed.isEmpty && model.draft?.known.isEmpty == false }
    private func save() { if ready { model.save(name: trimmed, asDefault: asDefault) } }
}

/// "Edit in Style…": which style, and which parts of it.
struct EditInStyleSheet: View {
    @Bindable var model: StylesModel
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit in Style").font(.headline)
                Text(intro).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.styles.isEmpty {
                Text("No styles yet. Open a finished video and choose Save as Style in the Project menu.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    ScrollView { VStack(spacing: 4) { ForEach(model.styles, id: \.id) { row($0) } } }.frame(width: 168)
                    Divider()
                    if let style = model.style { details(style) }
                }
                .frame(height: 380)
            }
            StyleProblem(text: model.problem)
            HStack {
                Spacer()
                Button(model.styles.isEmpty ? "Close" : "Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if !model.styles.isEmpty {
                    Button("Edit") { model.apply() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(model.style == nil || model.parts.isEmpty)
                }
            }
        }
        .padding(16).frame(width: 640)
        .uiTestID("edit-style-sheet")
    }

    private var unedited: Bool { ApplyStyle.isUnedited(project) }

    private var intro: String {
        if unedited, !model.parts.contains(.pacing) { return "Your footage is put on the timeline whole and given the looks." }
        if unedited { return "Your footage is transcribed on this Mac if needed, cut and given the looks. That can take some minutes." }
        return model.parts.contains(.pacing) ? "The video is cut again in the style's pacing. ⌘Z takes it back."
            : "Your cuts stay as they are. Switch on Pacing to cut the video again."
    }

    private func row(_ style: CreatorStyle) -> some View {
        let selected = style.id == model.picked
        return Button { model.picked = style.id } label: {
            HStack(spacing: 8) {
                Text(style.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if style.id == model.defaultID { Text("Default").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(8)
            .background(selected ? Surface.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(style.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func details(_ style: CreatorStyle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(StylePart.allCases, id: \.self) { part in
                let text = style.parts.summary(part)
                HStack(alignment: .top, spacing: 8) {
                    StylePartText(part: part, text: text ?? (part == .pacing ? "The usual rough cut" : "Not in this style"), said: text != nil)
                    Spacer(minLength: 8)
                    if text != nil || part == .pacing {
                        Toggle(part.title, isOn: Binding { model.parts.contains(part) } set: { on in
                            if on { model.parts.insert(part) } else { model.parts.remove(part) }
                        })
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Toggle("Use as my default style", isOn: Binding { style.id == model.defaultID } set: { model.setDefault($0) })
                    .disabled(model.styles.count == 1)
                Spacer()
                Button("Delete…") { deleting = true }.controlSize(.small)
                    .confirmationDialog("Delete the style “\(style.name)”?", isPresented: $deleting) {
                        Button("Delete", role: .destructive) { model.delete() }
                    } message: { Text("Videos edited in it stay as they are.") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// What was applied, what was not, and why.
struct StyleReportSheet: View {
    let report: StyleReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(report.changed ? "Edited in “\(report.style)”" : "Nothing to change").font(.headline)
                if report.changed { Text("⌘Z takes the edit back in one step.").font(.caption).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(report.steps, id: \.self) { step in
                    Text(step.prefix(1).uppercased() + step.dropFirst()).font(.callout)
                }
                ForEach(report.items, id: \.part) { item in
                    StylePartText(part: item.part, text: [item.applied ?? "Not applied", item.note].compactMap { $0 }.joined(separator: ": "), said: item.applied != nil)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 440)
        .uiTestID("style-report-sheet")
    }
}

private struct StylePartText: View {
    let part: StylePart
    let text: String
    let said: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(part.title).font(.callout).foregroundStyle(said ? .primary : .secondary).frame(width: 88, alignment: .leading)
            Text(text.prefix(1).uppercased() + text.dropFirst()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StyleProblem: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// On the timeline while there is footage and nothing on it.
struct StyleOffer: View {
    let model: StylesModel

    var body: some View {
        if model.offersEdit {
            HStack(spacing: 12) {
                Text("Your footage is not on the timeline yet.").font(.callout).foregroundStyle(.secondary)
                Button("Edit in Style…") { model.open(.apply) }
            }
            .padding(12)
            .background(Surface.raised, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct StyleSheets: ViewModifier {
    @Bindable var model: StylesModel
    let project: Project

    func body(content: Content) -> some View {
        content.sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .save: SaveStyleSheet(model: model)
            case .apply: EditInStyleSheet(model: model, project: project)
            case .report: if let report = model.report { StyleReportSheet(report: report) }
            }
        }
    }
}
