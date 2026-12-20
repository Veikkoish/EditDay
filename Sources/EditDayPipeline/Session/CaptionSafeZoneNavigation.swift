import EditDayCore

/// Finds captions whose rendered bounds overlap a platform's interface or leave its safe zone.
public enum CaptionSafeZoneNavigation {
    public static func violations(captions: [CaptionItem], bounds: [NormalizedRect], platform: Platform) -> [CaptionItem] {
        guard captions.count == bounds.count else { return [] }
        return zip(captions, bounds).compactMap { caption, rect in
            platform.safeZoneFinding(for: rect).isViolation ? caption : nil
        }.sorted { $0.outputStart < $1.outputStart }
    }

    /// Moves past the current caption, wrapping at either end of the output.
    public static func destination(in violations: [CaptionItem], at time: Double, forward: Bool) -> Double? {
        guard time.isFinite, let first = violations.first, let last = violations.last else { return nil }
        if forward {
            return violations.first { $0.outputStart > time + 0.000001 }?.outputStart ?? first.outputStart
        }
        let current = violations.first { $0.outputStart <= time && time < $0.outputEnd }
        return violations.last { $0.outputStart < (current?.outputStart ?? time) - 0.000001 }?.outputStart ?? last.outputStart
    }
}
