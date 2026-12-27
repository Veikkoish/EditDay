import Foundation

/// What a stretch of the video shows behind the speaker, summed up over its composition sections.
public enum PictureBackground: Equatable, Sendable {
    case recorded, cutout, hidden
    /// Parts of the stretch differ.
    case mixed

    /// `cutoutLayout`: the project cuts the person out wherever no section says otherwise (`layout: cutout`, ADR 0020).
    public static func of(_ range: Range<Int>, in sections: [CompositionSection], cutoutLayout: Bool = false) -> Self {
        var found: Set<CompositionSection.Mode> = [], covered = 0
        for section in sections {
            let part = section.clamped(to: range)
            guard !part.isEmpty else { continue }
            found.insert(section.mode)
            covered += part.count
        }
        if covered < range.count { found.insert(cutoutLayout ? .cutout : .video) }
        guard found.count <= 1 else { return .mixed }
        switch found.first {
        case .cutout: return .cutout
        case .hidden: return .hidden
        case .video, nil: return .recorded
        }
    }

    /// `sections` with the speaker cut out, or not, in `range`. Position, size and color stay as they are. Hidden parts
    /// stay hidden, unless all of the range is. Time that already is as asked gets no section.
    public static func setting(cutout: Bool, in range: Range<Int>, of sections: [CompositionSection],
                               cutoutLayout: Bool = false) -> [CompositionSection] {
        guard !range.isEmpty else { return sections }
        let allHidden = of(range, in: sections, cutoutLayout: cutoutLayout) == .hidden
        let wanted: CompositionSection.Mode = cutout ? .cutout : .video, inherited: CompositionSection.Mode = cutoutLayout ? .cutout : .video
        var result: [CompositionSection] = [], cursor = range.lowerBound
        func piece(_ section: CompositionSection, _ part: Range<Int>) -> CompositionSection {
            var piece = section
            (piece.startMs, piece.endMs) = (part.lowerBound, part.upperBound)
            return piece
        }
        func fill(to end: Int) {
            if wanted != inherited, cursor < end { result.append(CompositionSection(startMs: cursor, endMs: end, mode: wanted)) }
        }
        for section in sections.sorted(by: { $0.startMs < $1.startMs }) {
            let part = section.clamped(to: range)
            guard !part.isEmpty else { result.append(section); continue }
            if section.startMs < part.lowerBound { result.append(piece(section, section.startMs..<part.lowerBound)) }
            fill(to: part.lowerBound)
            var inside = piece(section, part)
            let changed = inside.mode != wanted && (inside.mode != .hidden || allHidden)
            if changed { inside.mode = wanted }
            if inside.mode != .cutout { inside.graphicsBehind = false }
            // A plain picture needs no section, nor does a cutout made from one when the whole video is cut out anyway.
            let placed = inside.centerX != 0.5 || inside.centerY != 0.5 || inside.scale != 1
            if inside.mode != inherited || placed || (inherited == .cutout && !changed) { result.append(inside) }
            if section.endMs > part.upperBound { result.append(piece(section, part.upperBound..<section.endMs)) }
            cursor = part.upperBound
        }
        fill(to: range.upperBound)
        return result.sorted { $0.startMs < $1.startMs }
    }
}

private extension CompositionSection {
    func clamped(to range: Range<Int>) -> Range<Int> { (startMs..<max(startMs, endMs)).clamped(to: range) }
}
