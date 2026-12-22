import EditDayCore
import EditDayPipeline
import SwiftUI

/// Template, backdrop and schema-driven values of a motion cutaway. Each field commits one `cutaway-params` edit.
struct MotionInspector: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still: Bool
    @State private var loaded: [MotionTemplateInfo] = []
    /// Settings a bespoke page declares (`MotionSettings`).
    @State private var pageSettings: JSONValue?
    @Environment(\.snapshotTemplates) private var preloaded
    private var templates: [MotionTemplateInfo] { preloaded.isEmpty ? loaded : preloaded }

    var body: some View {
        let params = cutaway.params?.objectValue ?? [:]
        let template = params["template"]?.stringValue
        let backdrop = params["backdrop"]?.stringValue ?? "scrim"
        let status = model.timeline.motionStatus[cutaway.id]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if model.timeline.rendering.contains(cutaway.id) {
                    badge("rendering…")
                } else if status?.stale == true {
                    badge("stale")
                    Button("Render now") { model.timeline.render(id: cutaway.id) }.font(.system(size: 11))
                } else if status != nil {
                    Text("Render up to date").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            ForEach(status?.notes ?? [], id: \.self) { note in
                Text(note).font(.system(size: 10)).foregroundStyle(.orange)
            }
            if let template {
                choice("Template", value: template, options: templates.map(\.name)) { picked in
                    var next = params
                    next["template"] = .string(picked)
                    // Keep only the values the new template knows.
                    let known = templates.first { $0.name == picked }?.schema?["properties"]?.objectValue ?? [:]
                    next["values"] = .object((params["values"]?.objectValue ?? [:]).filter { known[$0.key] != nil })
                    model.timeline.setParams(cutaway.id, .object(next), base: model.base)
                }
            }
            choice("Backdrop", value: backdrop, options: ["scrim", "solid", "none"]) { picked in
                var next = params
                next["backdrop"] = .string(picked)
                model.timeline.setParams(cutaway.id, .object(next), base: model.base)
            }
            ForEach(fields(template, params: params), id: \.name) { field in
                MotionValueField(model: model, cutaway: cutaway, field: field, still: still)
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

    private func badge(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.orange.opacity(0.75), in: Capsule())
    }

    @ViewBuilder
    private func choice(_ name: String, value: String, options: [String], set: @escaping (String) -> Void) -> some View {
        HStack {
            Text(name).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            if still {
                StillField(text: value)
            } else {
                Picker(name, selection: Binding(get: { value }, set: { if $0 != value { set($0) } })) {
                    ForEach(options.contains(value) ? options : options + [value], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
            }
        }
    }

    /// String, number and boolean properties of the template's schema, in name order.
    private func fields(_ template: String?, params: [String: JSONValue]) -> [MotionField] {
        let still = still ? try? MotionSettings.schema(params: cutaway.params, projectDir: model.directory) : nil
        let schema = template.map { name in templates.first { $0.name == name }?.schema } ?? pageSettings ?? still
        let properties = schema?["properties"]?.objectValue ?? [:]
        let values = params["values"]?.objectValue ?? [:]
        return properties.keys.sorted().compactMap { name in
            guard let type = properties[name]?["type"]?.stringValue, let kind = MotionField.Kind(rawValue: type) else { return nil }
            let property = properties[name]
            return MotionField(name: name, title: property?["title"]?.stringValue, kind: kind,
                               value: values[name] ?? property?["default"],
                               options: (property?["enum"]?.arrayValue ?? []).compactMap(\.stringValue),
                               minimum: property?["minimum"]?.doubleValue, maximum: property?["maximum"]?.doubleValue)
        }
    }
}

struct MotionField: Equatable {
    enum Kind: String { case string, number, integer, boolean }
    var name: String
    /// Label from the schema; nil = the name.
    var title: String?
    var kind: Kind
    var value: JSONValue?
    /// Allowed values of a string property (schema `enum`); empty = free text.
    var options: [String] = []
    var minimum: Double?
    var maximum: Double?

    var isColor: Bool { kind == .string && options.isEmpty && name.lowercased().hasSuffix("color") }
    var range: ClosedRange<Double>? {
        guard kind == .number || kind == .integer, let minimum, let maximum, minimum < maximum else { return nil }
        return minimum...maximum
    }

    var text: String {
        if let s = value?.stringValue { return s }
        guard let n = value?.doubleValue else { return "" }
        return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
    }

    /// The typed value for `input`; nil = remove the key. Throws away nothing silently: an unparsable number stays
    /// a string and is rejected by schema validation.
    func parse(_ input: String) -> JSONValue? {
        if input.isEmpty { return nil }
        switch kind {
        case .number, .integer: return Double(input).map { .number($0) } ?? .string(input)
        case .string, .boolean: return .string(input)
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
        HStack {
            Text(field.title ?? field.name).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                .lineLimit(1)
            if still {
                StillField(text: field.kind == .boolean ? (field.value == .bool(true) ? "on" : "off") : field.text)
            } else if field.kind == .boolean {
                Toggle(field.name, isOn: Binding(get: { field.value == .bool(true) }, set: { write(.bool($0), base: model.base) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Spacer()
            } else if !field.options.isEmpty {
                MotionOptionPicker(field: field) { write($0.map { .string($0) }, base: model.base) }
            } else if field.isColor {
                MotionColorField(field: field) { write($0.map { .string($0) }, base: model.base) }
            } else if let range = field.range {
                MotionSliderField(field: field, range: range,
                                  began: { base = model.base }) { write($0.map { .number($0) }, base: base ?? model.base) }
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

    private func write(_ value: JSONValue?, base: EditBase) {
        var params = cutaway.params?.objectValue ?? [:]
        var values = params["values"]?.objectValue ?? [:]
        values[field.name] = value
        params["values"] = .object(values)
        model.timeline.setParams(cutaway.id, .object(params), base: base)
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
