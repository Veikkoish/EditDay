import Foundation

/// What a stretch of the video shows behind the speaker, summed up over its composition sections.
public enum PictureBackground: Equatable, Sendable {
    case recorded, cutout, hidden
    /// Parts of the stretch differ.
    case mixed

    public static func of(_ range: Range<Int>, in sections: [CompositionSection]) -> Self {
        var found: Set<CompositionSection.Mode> = [], covered = 0
        for section in sections {
            let part = section.clamped(to: range)
            guard !part.isEmpty else { continue }
            found.insert(section.mode)
            covered += part.count
        }
        if covered < range.count { found.insert(.video) }
        guard found.count <= 1 else { return .mixed }
        switch found.first {
        case .cutout: return .cutout
        case .hidden: return .hidden
        case .video, nil: return .recorded
        }
    }

    /// `sections` with the speaker cut out, or not, in `range`. Position, size and color stay as they are. Hidden parts
    /// stay hidden, unless all of the range is.
    public static func setting(cutout: Bool, in range: Range<Int>, of sections: [CompositionSection]) -> [CompositionSection] {
        guard !range.isEmpty else { return sections }
        let allHidden = of(range, in: sections) == .hidden
        var result: [CompositionSection] = [], cursor = range.lowerBound
        func piece(_ section: CompositionSection, _ part: Range<Int>) -> CompositionSection {
            var piece = section
            (piece.startMs, piece.endMs) = (part.lowerBound, part.upperBound)
            return piece
        }
        func fill(to end: Int) {
            if cutout, cursor < end { result.append(CompositionSection(startMs: cursor, endMs: end, mode: .cutout)) }
        }
        for section in sections.sorted(by: { $0.startMs < $1.startMs }) {
            let part = section.clamped(to: range)
            guard !part.isEmpty else { result.append(section); continue }
            if section.startMs < part.lowerBound { result.append(piece(section, section.startMs..<part.lowerBound)) }
            fill(to: part.lowerBound)
            var inside = piece(section, part)
            if inside.mode != .hidden || allHidden { inside.mode = cutout ? .cutout : .video }
            if inside.mode != .cutout { inside.graphicsBehind = false }
            // A plain picture needs no section.
            if inside.mode != .video || inside.centerX != 0.5 || inside.centerY != 0.5 || inside.scale != 1 { result.append(inside) }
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
