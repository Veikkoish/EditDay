import AppKit
import EditDayCore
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
            if !field.text.isEmpty {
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

/// Slider for a number with a schema range; one edit on release.
struct MotionSliderField: View {
    let field: MotionField
    let range: ClosedRange<Double>
    let began: () -> Void
    let set: (Double?) -> Void
    @State private var value = 0.0

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $value, in: range) { editing in
                if editing { began() } else { commit() }
            }
            .controlSize(.small)
            Text(value.formatted(.number.precision(.fractionLength(field.kind == .integer ? 0 : 1))))
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
        .onAppear { value = field.value?.doubleValue ?? (range.lowerBound + range.upperBound) / 2 }
        .onChange(of: field.value) { _, new in if let new = new?.doubleValue { value = new } }
    }

    private func commit() {
        let next = field.kind == .integer ? value.rounded() : value.rounded(toPlaces: 1)
        if next != field.value?.doubleValue { set(next) }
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

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let f = pow(10, Double(places))
        return (self * f).rounded() / f
    }
}
