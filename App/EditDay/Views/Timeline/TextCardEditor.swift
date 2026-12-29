import EditDayCore
import EditDayPipeline
import SwiftUI

struct TextCardEdit: Identifiable {
    let cutaway: Cutaway
    let base: EditBase
    var id: String { cutaway.id }
}

/// One draft, one save/undo. Preview renders never write a timeline version.
struct TextCardEditor: View {
    let model: ProjectModel
    let edit: TextCardEdit
    var still = false
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var font: String
    @State private var color: String
    @State private var preview: CGImage?
    @State private var rendering = false
    @State private var renderToken = UUID()
    @State private var failure: String?
    @State private var saving = false

    init(model: ProjectModel, edit: TextCardEdit, still: Bool = false, initialPreview: CGImage? = nil) {
        self.model = model; self.edit = edit; self.still = still
        _preview = State(initialValue: initialPreview)
        let values = edit.cutaway.params?["values"]
        _text = State(initialValue: values?["text"]?.stringValue ?? "")
        _font = State(initialValue: values?["font"]?.stringValue ?? "rounded")
        _color = State(initialValue: values?["color"]?.stringValue ?? "#ffffff")
    }
    private var params: JSONValue {
        var params = edit.cutaway.params?.objectValue ?? [:]
        var values = params["values"]?.objectValue ?? [:]
        values["text"] = .string(text)
        values["font"] = font == "rounded" && values["font"] == nil ? nil : .string(font)
        values["color"] = color == "#ffffff" && values["color"] == nil ? nil : .string(color)
        params["values"] = .object(values)
        return .object(params)
    }
    private var aspect: Double { edit.cutaway.frameAspect(in: model.content.inputs.project.format) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Edit text card").font(.headline)
                Spacer()
                if rendering { ProgressView().controlSize(.small); Text("Rendering…").font(.caption) }
            }
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12))
                    if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFit() }
                }
                .frame(width: 240 * min(1, aspect), height: 240 / max(1, aspect))
                VStack(alignment: .leading, spacing: 10) {
                    if still {
                        Text(text).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                        StillField(text: font)
                        StillField(text: color)
                    } else {
                    TextField("Text", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { save() } }
                    Picker("Font", selection: $font) {
                        Text("Rounded").tag("rounded"); Text("Sans").tag("sans")
                        Text("Serif").tag("serif"); Text("Mono").tag("mono")
                    }
                    TextField("Color, e.g. #ffffff", text: $color).textFieldStyle(.roundedBorder)
                    }
                    Text("Draft preview · Save adds one undo step.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(saving ? "Saving…" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16).frame(width: 440)
        .task(id: params) { if !still { await renderDraft() } }
    }
    private func renderDraft() async {
        let token = UUID()
        renderToken = token
        rendering = true
        failure = nil
        let params = params
        defer { if renderToken == token { rendering = false } }
        do {
            try await Task.sleep(for: .milliseconds(50))
            let image = try await TextCardPreview.image(cutaway: edit.cutaway, params: params,
                inputs: model.content.inputs, projectDir: model.directory, with: model.textCards.still)
            guard !Task.isCancelled, renderToken == token else { return }
            preview = image
        } catch {
            if !Task.isCancelled, renderToken == token { failure = error.localizedDescription }
        }
    }
    private func save() {
        guard !saving else { return }
        let params = params, base = edit.base, id = edit.id
        if params == edit.cutaway.params { dismiss(); return }
        saving = true
        Task {
            let ok = await model.commit { session throws(PipelineError) in
                try await session.setCutawayParams(id: id, params: params, expected: base)
            }
            saving = false
            if ok { model.timeline.render(id: id); dismiss() }
            else { failure = "The card could not be saved. Your draft is still here; copy it before closing." }
        }
    }
}
