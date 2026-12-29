import AppKit
import EditDayCore
import EditDayPipeline
import SwiftUI

/// Dropdown for a schema `enum` property. "Default" removes the key.
struct MotionOptionPicker: View {
    let field: MotionField
    let set: (String?) -> Void

    var body: some View {
        Picker(field.name, selection: Binding(get: { field.text }, set: { if $0 != field.text { set($0.isEmpty ? nil : $0) } })) {
            Text("Default").tag("")
            ForEach(field.options, id: \.self) { Text($0.capitalized).tag($0) }
            if !field.text.isEmpty, !field.options.contains(field.text) { Text(field.text).tag(field.text) }
        }
        .labelsHidden().controlSize(.small)
    }
}

/// Left, center and right, as in a text editor.
struct MotionAlignmentField: View {
    let field: MotionField
    let set: (String) -> Void

    var body: some View {
        let now = field.text.isEmpty ? "center" : field.text
        HStack(spacing: 0) {
            ForEach(["left", "center", "right"], id: \.self) { side in
                ToolbarButton("text.align\(side)", help: "Align \(side)", active: now == side) { if now != side { set(side) } }
            }
            Spacer()
        }
    }
}

/// Colour well for a CSS-colour string. Picking commits one edit shortly after the last change.
struct MotionColorField: View {
    let field: MotionField
    let set: (String?) -> Void
    @State private var color = Color.white
    @State private var pending: Task<Void, Never>?

    var body: some View {
        HStack {
            ColorPicker(field.name, selection: $color, supportsOpacity: false).labelsHidden()
            Spacer()
            if field.isSet {
                Button("Reset") { pending?.cancel(); set(nil) }.controlSize(.small).font(.system(size: 11))
            }
        }
        .onAppear { color = Self.color(field.text) ?? .white }
        .onChange(of: field.text) { _, new in if pending == nil { color = Self.color(new) ?? .white } }
        .onChange(of: color) { _, new in
            let hex = Self.hex(new)
            guard hex.lowercased() != field.text.lowercased(), hex != Self.hex(Self.color(field.text) ?? .white) else { return }
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                set(hex)
                pending = nil
            }
        }
    }

    static func hex(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    static func color(_ text: String) -> Color? {
        var s = text.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return ["white": Color.white, "black": .black, "red": .red, "yellow": .yellow,
                                              "green": .green, "blue": .blue, "orange": .orange][s.lowercased()] }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return Color(.sRGB, red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255,
                     blue: Double(v & 255) / 255)
    }
}

/// Slider for a number with a schema range; one edit on release. `drag` gets every value on the way there, and nil when it ends where it began.
struct MotionSliderField: View {
    let field: MotionField
    let range: ClosedRange<Double>
    let began: () -> Void
    var drag: ((Double?) -> Void)?
    let set: (Double?) -> Void
    @State private var value = 0.0
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $value, in: range) { editing in
                dragging = editing
                if editing { began() } else { commit() }
            }
            .controlSize(.small)
            Text(value.formatted(.number.precision(.fractionLength(field.kind == .integer ? 0 : 1))))
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
        .onAppear { value = field.value?.doubleValue ?? (range.lowerBound + range.upperBound) / 2 }
        .onChange(of: field.value) { _, new in if !dragging, let new = new?.doubleValue { value = new } }
        .onChange(of: value) { if dragging { drag?(next) } }
    }

    private var next: Double { field.kind == .integer ? value.rounded() : value.rounded(toPlaces: 1) }

    private func commit() {
        if next != field.value?.doubleValue { set(next) } else { drag?(nil) }
    }
}

/// Stepper for a number without a known range.
struct MotionStepperField: View {
    let field: MotionField
    let set: (Double?) -> Void

    var body: some View {
        let current = field.value?.doubleValue ?? 0
        let step = field.kind == .integer ? 1 : max(0.1, (abs(current) * 0.1).rounded(toPlaces: 1))
        HStack {
            Text(field.text.isEmpty ? "Default" : field.text).font(.system(size: 11).monospacedDigit())
            Stepper(field.name, onIncrement: { set(current + step) }, onDecrement: { set(current - step) })
                .labelsHidden().controlSize(.small)
            Spacer()
        }
    }
}

/// Rows of text, such as the labels of a diagram or the events of a timeline. One edit when a field is left, a row is
/// removed or Return is pressed.
struct MotionRowsField: View {
    let field: MotionField
    var still = false
    let began: () -> Void
    let set: (JSONValue?) -> Void
    @State private var rows: [[String]] = []
    /// Return and the loss of focus after it are one edit.
    @State private var sent: JSONValue?
    @FocusState private var focus: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array((still ? field.rows : rows).enumerated()), id: \.offset) { index, row in
                HStack(spacing: 4) {
                    ForEach(Array(field.columns.enumerated()), id: \.offset) { part, column in
                        if still { StillField(text: row[part]) } else {
                            TextField(column.title, text: text(index, part)).textFieldStyle(.roundedBorder).font(.system(size: 11))
                                .focused($focus, equals: index * field.columns.count + part).onSubmit(commit)
                                .help(field.columns.count > 1 ? column.title : "")
                        }
                    }
                    Button("Remove", systemImage: "minus.circle") { began(); rows.remove(at: index); commit() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this row")
                        .disabled(rows.count <= max(1, field.rowLimits.lowerBound))
                }
            }
            if (still ? field.rows : rows).count < field.rowLimits.upperBound {
                Button("Add", systemImage: "plus") {
                    rows.append(field.columns.map { _ in "" })
                    focus = (rows.count - 1) * field.columns.count
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .onAppear { rows = field.rows }
        .onChange(of: field.value) { rows = field.rows }
        .onChange(of: focus) { old, now in
            if old == nil { began(); sent = nil }
            if now == nil { commit() }
        }
    }

    private func text(_ row: Int, _ part: Int) -> Binding<String> {
        Binding { rows.indices.contains(row) ? rows[row][part] : "" } set: { if rows.indices.contains(row) { rows[row][part] = $0 } }
    }

    private func commit() {
        let next = field.value(rows: rows)
        guard next != field.value, next == nil || next != sent else { return }
        sent = next
        set(next)
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let f = pow(10, Double(places))
        return (self * f).rounded() / f
    }
}
