import Foundation

enum Format {
    /// Fixed decimals, trimming a trailing ".0" when `decimals` is 0-or-more and the value is integral for fps.
    static func number(_ value: Double, _ decimals: Int? = nil) -> String {
        if let decimals { return String(format: "%.\(decimals)f", value) }
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%g", rounded)
    }

    /// Uses a true minus sign.
    static func rotation(_ degrees: Int) -> String {
        degrees < 0 ? "−\(-degrees)" : "\(degrees)"
    }

    static func size(_ width: Int?, _ height: Int?) -> String {
        guard let width, let height else { return "audio" }
        return "\(width)×\(height)"
    }

    /// `mm:ss.s`.
    static func timestamp(_ seconds: Double) -> String {
        let tenths = Int((max(seconds, 0) * 10).rounded())
        return String(format: "%02d:%02d.%d", tenths / 600, (tenths % 600) / 10, tenths % 10)
    }
}
