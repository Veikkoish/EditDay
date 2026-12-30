import EditDayCore
import EditDayPipeline
import SwiftUI

/// The settings of a motion graphic, in the same groups for every graphic. Each field commits one `cutaway-params` edit.
struct MotionInspector: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still: Bool
    /// Only the few settings the inspector shows.
    var quick = false
    @State private var loaded: [MotionTemplateInfo] = []
    /// Settings a bespoke page declares (`MotionSettings`).
    @State private var pageSettings: JSONValue?
    @Environment(\.snapshotTemplates) private var preloaded
    private var templates: [MotionTemplateInfo] { preloaded.isEmpty ? loaded : preloaded }

    /// What is drawn between the video and the graphic (`params.backdrop`).
    private enum Backdrop: String, CaseIterable, Identifiable {
        case scrim = "Dim", solid = "Solid", none = "None"
        var id: String { rawValue }
        var key: String { switch self { case .scrim: "scrim"; case .solid: "solid"; case .none: "none" } }
    }

    var body: some View {
        let params = cutaway.params?.objectValue ?? [:]
        let template = params["template"]?.stringValue
        let fields = fields(template, params: params)
        VStack(alignment: .leading, spacing: 8) {
            status
            if quick {
                rows(MotionField.quick(fields))
                rows(MotionField.behindText(fields))
            } else {
                heading("Colors")
                rows(fields.filter { $0.group == .colors })
                backdrop(params)
                let shared = fields.filter { $0.group == .linesAndText }
                if !shared.isEmpty { heading("Lines and text") }
                rows(shared)
                let behind = MotionField.behindText(fields)
                if !behind.isEmpty { heading("Background and outline") }
                rows(behind)
                heading("Only in this graphic")
                if let template { templatePicker(template, params: params) }
                rows(fields.filter { $0.group == .own })
            }
        }
        .disabled(model.timeline.committing)
        .task { loaded = MotionPipeline().templates() }
        .task(id: cutaway.asset) {
            guard template == nil else { return }
            let directory = model.directory, params = cutaway.params
            pageSettings = await Task.detached { try? MotionSettings.schema(params: params, projectDir: directory) }.value
        }
    }

    @ViewBuilder private var status: some View {
        let status = model.timeline.motionStatus[cutaway.id]
        if model.timeline.rendering.contains(cutaway.id) {
            Text("Rendering… The preview updates when it is done.").font(.caption).foregroundStyle(.secondary)
        } else if status?.stale == true {
            HStack(spacing: 8) {
                Text("Not rendered with these settings yet").font(.caption).foregroundStyle(.orange)
                Button("Render Now") { model.timeline.render(id: cutaway.id) }.controlSize(.small)
            }
        }
        ForEach(status?.notes ?? [], id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8)
    }

    private func rows(_ fields: [MotionField]) -> some View {
        ForEach(fields, id: \.name) { MotionValueField(model: model, cutaway: cutaway, field: $0, still: still) }
    }

    private func backdrop(_ params: [String: JSONValue]) -> some View {
        let key = params["backdrop"]?.stringValue ?? "scrim"
        return HStack(spacing: 8) {
            Text("Behind it").font(.caption).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            SegmentedBar(options: Backdrop.allCases, selection: Binding { Backdrop.allCases.first { $0.key == key } ?? .scrim } set: { picked in
                guard picked.key != key else { return }
                var next = params
                next["backdrop"] = .string(picked.key)
                model.timeline.setParams(cutaway.id, .object(next), base: model.base)
            }, label: { $0.rawValue }, horizontalPadding: 8)
        }
    }

    private func templatePicker(_ template: String, params: [String: JSONValue]) -> some View {
        HStack(spacing: 8) {
            Text("Kind").font(.caption).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            if still { StillField(text: Self.title(template)) } else {
                let names = templates.map(\.name)
                Picker("Kind", selection: Binding { template } set: { picked in
                    guard picked != template else { return }
                    var next = params
                    next["template"] = .string(picked)
                    // Keep only the values the new template knows.
                    let known = templates.first { $0.name == picked }?.schema?["properties"]?.objectValue ?? [:]
                    next["values"] = .object((params["values"]?.objectValue ?? [:]).filter { known[$0.key] != nil })
                    model.timeline.setParams(cutaway.id, TextCard.fresh(.object(next), inputs: model.content.inputs), base: model.base)
                }) {
                    ForEach(names.contains(template) ? names : names + [template], id: \.self) { Text(Self.title($0)).tag($0) }
                }
                .labelsHidden().controlSize(.small)
            }
        }
    }

    static func title(_ template: String) -> String {
        GraphicStarter.all.first { $0.template == template }?.name ?? (template == "text-card" ? "Text card" : template)
    }

    private func fields(_ template: String?, params: [String: JSONValue]) -> [MotionField] {
        let still = still ? try? MotionSettings.schema(params: cutaway.params, projectDir: model.directory) : nil
        let schema = template.map { name in templates.first { $0.name == name }?.schema } ?? pageSettings ?? still
        let fields = MotionField.all(schema: schema, values: params["values"]?.objectValue ?? [:])
        guard TextCard.isCard(cutaway) else { return fields }
        return fields.map { field in
            var field = field
            switch field.name {
            case "size":
                // The one size of a text: as it is seen, with what the overlay's saved size makes of it.
                let scale = TextCard.scale(cutaway)
                field.value = .number(TextCard.shownSize(cutaway))
                (field.minimum, field.maximum) = (TextCard.sizes.lowerBound * scale, TextCard.sizes.upperBound * scale)
            case "width" where !field.isSet: field.value = .number(TextCard.box(cutaway, inputs: model.content.inputs).width * 100)
            case "outlineWidth" where !field.isSet: field.value = .number(TextCard.outlineWidth(cutaway.params?["values"]))
            default: break
            }
            return field
        }
    }
}

struct MotionValueField: View {
    let model: ProjectModel
    let cutaway: Cutaway
    let field: MotionField
    var still: Bool
    @State private var draft = ""
    /// State the edit started on (focus gained).
    @State private var base: EditBase?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: field.kind == .array ? .top : .center) {
            Text(field.label).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                .lineLimit(1).help(field.label)
            if field.kind == .array {
                MotionRowsField(field: field, still: still, began: { base = model.base }) { write($0, base: base ?? model.base) }
            } else if still {
                StillField(text: field.kind == .boolean ? (field.value == .bool(true) ? "on" : "off") : field.text)
            } else if field.kind == .boolean {
                Toggle(field.name, isOn: Binding(get: { field.value == .bool(true) }, set: { write(.bool($0), base: model.base) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Spacer()
            } else if field.name == "align", field.options.contains("center") {
                MotionAlignmentField(field: field) { write(.string($0), base: model.base) }
            } else if !field.options.isEmpty {
                MotionOptionPicker(field: field) { write($0.map { .string($0) }, base: model.base) }
            } else if field.isColor {
                MotionColorField(field: field) { write($0.map { .string($0) }, base: model.base) }
            } else if let range = field.range {
                slider(range)
            } else if field.kind == .number || field.kind == .integer {
                MotionStepperField(field: field) { write($0.map { .number($0) }, base: model.base) }
            } else {
                TextField("", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .focused($focused)
                    .onSubmit { commit() }
                    .onChange(of: focused) { _, now in
                        if now { base = model.base } else { commit() }
                    }
            }
        }
        .onAppear { draft = field.text }
        .onChange(of: field) { _, new in
            if !focused { draft = new.text }
        }
    }

    private func commit() {
        guard let started = base, draft != field.text else { return }
        base = nil  // Return, then focus loss: one commit
        write(field.parse(draft), base: started)
    }

    private var isCard: Bool { TextCard.isCard(cutaway) }

    private func slider(_ range: ClosedRange<Double>) -> some View {
        let drag: ((Double?) -> Void)? = isCard ? { draft($0) } : nil
        return MotionSliderField(field: field, range: range, began: {
            base = model.base
            if isCard { model.playback.pause() }
        }, drag: drag) { write($0.map { JSONValue.number($0) }, base: base ?? model.base) }
    }

    private func params(_ value: JSONValue?) -> JSONValue {
        var value = value
        if isCard, field.name == "size", let shown = value?.doubleValue { value = .number(TextCard.size(shown: shown, cutaway)) }
        return TextCard.setting(cutaway.params, field.name, value)
    }

    /// The preview follows the slider.
    private func draft(_ value: Double?) {
        if let value { model.textCards.draft(cutaway.id, params: params(.number(value))) } else { model.textCards.endDraft(cutaway.id, saved: false) }
    }

    private func write(_ value: JSONValue?, base: EditBase) {
        let id = cutaway.id
        model.timeline.setParams(id, params(value), base: base) { model.textCards.endDraft(id, saved: $0) }
    }
}

/// Static stand-in for a text field or picker in snapshots.
struct StillField: View {
    let text: String

    var body: some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: 11)).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
    }
}

extension EnvironmentValues {
    /// Motion templates loaded up front for `--snapshot` (ImageRenderer does not run `.task`).
    @Entry var snapshotTemplates: [MotionTemplateInfo] = []
}
