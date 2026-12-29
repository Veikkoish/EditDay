import EditDayCore
import Foundation

/// What a style says, in words: for `eday style show` and the app.
extension StyleParts {
    /// Nil when the style says nothing about `part`.
    public func summary(_ part: StylePart) -> String? {
        switch part {
        case .pacing: pacing.map(Self.line)
        case .format: format.map { [$0.shape, $0.fps.map { "\(Format.number($0)) fps" }].compactMap { $0 }.joined(separator: ", ") }
        case .framing: framing.map(Self.line)
        case .transitions: transitions.map(Self.line)
        case .captions: captions.map(Self.line)
        case .overlays: overlays.map(Self.line)
        case .color: color.map { grade in
            let own = (grade.look == nil ? grade : { var g = grade; g.look = nil; return g }())
            return [grade.look.map { "look \($0.name)" + ($0.amount == 1 ? "" : " at \(Int(($0.amount * 100).rounded())) %") },
                    grade.look == nil || !own.isIdentity ? "own grade" : nil].compactMap { $0 }.joined(separator: " and ")
        }
        case .audio: audio.map(Self.line)
        }
    }

    /// Two digits at most, and none that say nothing: 14, 0.45.
    private static func short(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() && abs(rounded) < 1e6 ? "\(Int(rounded))" : "\(rounded)"
    }

    private static func line(_ p: StylePacing) -> String {
        "keeps pauses up to \(Self.short(p.longestPause)) s, \(Self.short(p.before)) s before and \(Self.short(p.after)) s after speech"
            + (p.clipSeconds.map { ", clips of about \(Self.short($0)) s" } ?? "")
    }

    private static func line(_ f: StyleFraming) -> String {
        var out: [String] = []
        switch f.picture {
        case StyleFraming.face: out.append("follows the face")
        case StyleFraming.fit: out.append("whole picture" + (f.backdrop == nil ? "" : " on a blurred background"))
        case StyleFraming.middle: out.append("middle of the picture")
        default: break
        }
        if let scale = f.scale { out.append("\(Int((scale * 100).rounded())) % size") }
        let closer = f.punchInScale.map { " \(Self.short($0))×" } ?? ""
        switch f.punchIn {
        case StyleFraming.alternate: out.append("every other jump cut\(closer) closer")
        case StyleFraming.all: out.append("all clips\(closer) closer")
        case StyleFraming.none: out.append("no punch-ins")
        default: break
        }
        return out.joined(separator: ", ")
    }

    private static func line(_ t: StyleTransitions) -> String {
        guard t.every > 0, let transition = t.transition else { return "plain cuts" }
        let place = switch t.every { case 1: "at every cut"; case 2: "at every other cut"; default: "at one cut in \(t.every)" }
        return "\(transition.kind.title) \(Self.short(transition.seconds)) s \(place)"
    }

    private static func line(_ c: CaptionDefault) -> String {
        let name = c.preset == "default" ? "standard" : c.preset
        return [name, c.style.font, c.style.highlight.flatMap { $0.isDrawn ? "spoken word in \($0 == .box ? "a box" : "color")" : nil },
                c.style.pop.flatMap { $0.isDrawn ? "pop by \($0.rawValue)" : nil }].compactMap { $0 }.joined(separator: ", ")
    }

    private static func line(_ o: StyleOverlays) -> String {
        [o.animateIn.map { "in: \($0.summary(.in))" }, o.animateOut.map { "out: \($0.summary(.out))" },
         o.fades.map { "fades \(Self.short($0.fadeIn)) and \(Self.short($0.fadeOut)) s" }].compactMap { $0 }.joined(separator: ", ")
    }

    private static func line(_ a: StyleAudio) -> String {
        let out = [a.mix.camera.gainDB == 0 ? nil : "camera \(Self.short(a.mix.camera.gainDB)) dB", a.mix.loudness.map { "\(Self.short($0)) LUFS" },
                   a.duck.map { "music \(Self.short($0.by)) dB lower under speech" }].compactMap { $0 }
        return out.isEmpty ? "sound settings" : out.joined(separator: ", ")
    }
}
