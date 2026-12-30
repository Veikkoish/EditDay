import Foundation

/// The names of a grade's values for `key=value` edits, the panel and reports: one list for all of them.
public enum GradeField {
    public struct Number: Sendable, Identifiable {
        public let key: String
        public let title: String
        public let range: ClosedRange<Double>
        public let path: WritableKeyPath<ColorAdjust, Double> & Sendable
        public var id: String { key }
    }

    public static let light: [Number] = [
        .init(key: "exposure", title: "Exposure", range: -2...2, path: \.exposure),
        .init(key: "contrast", title: "Contrast", range: -1...1, path: \.contrast),
        .init(key: "highlights", title: "Highlights", range: -1...1, path: \.highlights),
        .init(key: "shadows", title: "Shadows", range: -1...1, path: \.shadows),
        .init(key: "whites", title: "Whites", range: -1...1, path: \.whites),
        .init(key: "blacks", title: "Blacks", range: -1...1, path: \.blacks),
    ]
    public static let color: [Number] = [
        .init(key: "temperature", title: "Temperature", range: -1...1, path: \.temperature),
        .init(key: "tint", title: "Tint", range: -1...1, path: \.tint),
        .init(key: "saturation", title: "Saturation", range: -1...1, path: \.saturation),
        .init(key: "vibrance", title: "Vibrance", range: -1...1, path: \.vibrance),
    ]
    public static let detail: [Number] = [
        .init(key: "sharpen", title: "Sharpen", range: 0...1, path: \.sharpen),
        .init(key: "denoise", title: "Denoise", range: 0...1, path: \.denoise),
        .init(key: "vignette", title: "Vignette", range: 0...1, path: \.vignette),
    ]
    public static let wheels: [(key: String, title: String, path: WritableKeyPath<ColorAdjust, ColorWheel> & Sendable)] = [
        ("lift", "Lift", \.lift), ("gamma", "Gamma", \.gamma), ("gain", "Gain", \.gain),
    ]
    static let curves: [(key: String, path: WritableKeyPath<ColorAdjust, [CurvePoint]> & Sendable)] = [
        ("curve", \.curves.master), ("curve.red", \.curves.red), ("curve.green", \.curves.green), ("curve.blue", \.curves.blue),
    ]
    static let wheelParts: [(key: String, range: ClosedRange<Double>, path: WritableKeyPath<ColorWheel, Double> & Sendable)] = [
        ("hue", 0...360, \.hue), ("amount", 0...1, \.amount), ("level", -1...1, \.level),
    ]

    public struct Problem: Error, Sendable, Equatable { public let message: String }

    /// Applies `key=value`, or `key+=value` / `key-=value` to nudge a number from where it is.
    public static func apply(_ text: String, to grade: inout ColorAdjust) throws(Problem) {
        guard let equals = text.firstIndex(of: "=") else { throw Problem(message: "expected key=value: \(text)") }
        var key = String(text[..<equals]).trimmingCharacters(in: .whitespaces)
        let value = String(text[text.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        var sign: Double?
        if let last = key.last, last == "+" || last == "-" { sign = last == "+" ? 1 : -1; key.removeLast() }

        if let curve = curves.first(where: { $0.key == key }) {
            guard sign == nil else { throw Problem(message: "\(key) takes points, not a nudge") }
            grade[keyPath: curve.path] = try points(value, key: key)
            return
        }
        if key == "look.amount" {
            guard var look = grade.look else { throw Problem(message: "there is no look to set the amount of; use eday grade look") }
            look.amount = try number(value, from: look.amount, sign: sign, in: 0...1, key: key)
            grade.look = look
            return
        }
        if key == "lut.amount" {
            guard var lut = grade.lut else { throw Problem(message: "there is no LUT to set the strength of; use eday grade lut") }
            lut.amount = try number(value, from: lut.amount, sign: sign, in: 0...1, key: key)
            grade.lut = lut
            return
        }
        let parts = key.split(separator: ".").map(String.init)
        if parts.count == 2, let wheel = wheels.first(where: { $0.key == parts[0] }), let part = wheelParts.first(where: { $0.key == parts[1] }) {
            var changed = grade[keyPath: wheel.path]
            if part.key == "hue", let sign, let turn = Double(value), turn.isFinite {
                changed.hue += sign * turn  // a circle: past red comes orange, not a stop
                changed = changed.clamped
            } else {
                changed[keyPath: part.path] = try number(value, from: changed[keyPath: part.path], sign: sign, in: part.range, key: key)
            }
            grade[keyPath: wheel.path] = changed
            return
        }
        guard let field = (light + color + detail).first(where: { $0.key == key }) else {
            throw Problem(message: "unknown value \(key). Use \(help)")
        }
        grade[keyPath: field.path] = try number(value, from: grade[keyPath: field.path], sign: sign, in: field.range, key: key)
    }

    public static var help: String {
        "exposure (EV, -2…2); \((light.dropFirst() + color).map(\.key).joined(separator: ", ")) (-1…1); "
            + "\(detail.map(\.key).joined(separator: ", ")), lut.amount, look.amount (0…1); lift, gamma, gain with .hue (degrees), .amount (0…1), "
            + ".level (-1…1); curve, curve.red, curve.green, curve.blue as \"0,0 0.25,0.2 1,1\""
    }

    private static func number(_ text: String, from old: Double, sign: Double?, in range: ClosedRange<Double>, key: String) throws(Problem) -> Double {
        guard let v = Double(text), v.isFinite else { throw Problem(message: "\(key) needs a number, not \"\(text)\"") }
        if let sign { return min(max(old + sign * v, range.lowerBound), range.upperBound) }
        guard range.contains(v) else { throw Problem(message: "\(key) must be \(short(range.lowerBound))…\(short(range.upperBound))") }
        return v
    }

    private static func points(_ text: String, key: String) throws(Problem) -> [CurvePoint] {
        if text.isEmpty || text == "none" { return [] }
        var out: [CurvePoint] = []
        for pair in text.split(separator: " ") {
            let xy = pair.split(separator: ",").compactMap { Double($0) }
            guard xy.count == 2, xy.allSatisfy((0.0...1.0).contains) else { throw Problem(message: "\(key) needs points like \"0,0 0.25,0.2 1,1\"") }
            out.append(CurvePoint(xy[0], xy[1]))
        }
        guard out.count >= 2, out.count <= ColorCurves.maxPoints else { throw Problem(message: "\(key) needs 2 to \(ColorCurves.maxPoints) points") }
        return out
    }

    public static func short(_ v: Double) -> String {
        let r = (v * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(format: "%g", r)
    }

    /// The values that are set, in the form `apply` takes, e.g. `exposure=0.3 lift.hue=200`. Empty when untouched.
    public static func summary(_ grade: ColorAdjust) -> String {
        var out = (light + color + detail).filter { abs(grade[keyPath: $0.path]) >= 0.005 }.map { "\($0.key)=\(short(grade[keyPath: $0.path]))" }
        for wheel in wheels {
            let w = grade[keyPath: wheel.path]
            if w.amount >= 0.005 { out += ["\(wheel.key).hue=\(short(w.hue.rounded()))", "\(wheel.key).amount=\(short(w.amount))"] }
            if abs(w.level) >= 0.005 { out.append("\(wheel.key).level=\(short(w.level))") }
        }
        for curve in curves where !grade[keyPath: curve.path].isEmpty {
            out.append("\"\(curve.key)=\(grade[keyPath: curve.path].map { "\(short($0.x)),\(short($0.y))" }.joined(separator: " "))\"")
        }
        if let lut = grade.lut { out.append("lut \"\(lut.name)\" \(Int((lut.amount * 100).rounded()))%") }
        if let look = grade.look { out.append("look \"\(look.name)\" \(Int((look.amount * 100).rounded()))%") }
        return out.joined(separator: " ")
    }

    /// The same for people, with the panel's names and numbers, e.g. `Exposure +0.3, Contrast +12, Lift, Cinematic 70%`.
    public static func description(_ grade: ColorAdjust) -> String {
        var out = (light + color + detail).filter { abs(grade[keyPath: $0.path]) >= 0.005 }.map { field in
            let v = grade[keyPath: field.path], sign = v > 0 ? "+" : ""
            return "\(field.title) \(sign)\(field.key == "exposure" ? short(v) : String(Int((v * 100).rounded())))"
        }
        out += wheels.filter { !grade[keyPath: $0.path].isIdentity }.map(\.title)
        if !grade.curves.isIdentity { out.append("Curves") }
        if let lut = grade.lut { out.append("LUT \(lut.name) \(Int((lut.amount * 100).rounded()))%") }
        if let look = grade.look { out.append("\(look.name) \(Int((look.amount * 100).rounded()))%") }
        return out.joined(separator: ", ")
    }

    /// What the grade of the whole video adds to clips of which `taking` have it, e.g. `Cinematic 70%`. Nil when they get nothing from it.
    public static func fromVideo(_ grade: ColorAdjust?, taking: Int, of count: Int) -> String? {
        guard taking > 0, let grade, case let text = description(grade), !text.isEmpty else { return nil }
        return taking < count ? "\(text), on \(taking) of \(count) clips" : text
    }
}
