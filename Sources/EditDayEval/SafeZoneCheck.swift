import EditDayCore
import Foundation

/// One rasterized caption: its text, output-time start and frame normalized to the 9:16 CANVAS (top-left origin).
public struct CaptionFrame: Sendable, Equatable {
    public var text: String
    public var start: Double
    public var rect: NormalizedRect
    public init(text: String, start: Double, rect: NormalizedRect) { self.text = text; self.start = start; self.rect = rect }
}

public struct PlatformSafeZoneResult: Codable, Sendable, Equatable {
    public var platform: Platform.ID
    public var violations: Int
    /// Captions crossing each edge (one caption can cross several).
    public var top: Int
    public var bottom: Int
    public var left: Int
    public var right: Int
    /// Captions under the app's right action column.
    public var actionColumn: Int
    /// The violating caption that sticks out furthest, and by how much (fraction of canvas width or height).
    public var worstText: String?
    public var worstStart: Double?
    public var worstOverflow: Double
}

public struct SafeZoneReport: Codable, Sendable, Equatable {
    public var captions: Int
    /// Cutaway frames checked as well (nil in reports written before graphics were checked).
    public var graphics: Int?
    public var platforms: [PlatformSafeZoneResult]
    public var pass: Bool { platforms.allSatisfy { $0.violations == 0 } }

    func markdownLines() -> [String] {
        var l = ["", "Safe zones: \(pass ? "PASS" : "FAIL") (\(captions) captions\(graphics.map { $0 > 0 ? ", \($0) graphics" : "" } ?? ""))"]
        for p in platforms {
            var s = "- \(p.platform.rawValue): \(p.violations) violation\(p.violations == 1 ? "" : "s")"
            if p.violations > 0 {
                let edges = [("top", p.top), ("bottom", p.bottom), ("left", p.left), ("right", p.right), ("action column", p.actionColumn)]
                    .filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }
                s += " (\(edges.joined(separator: ", ")))"
                if let t = p.worstText, let at = p.worstStart {
                    s += String(format: "; worst \"%@\" at %.1f s, %.1f%% out", t, at, p.worstOverflow * 100)
                }
            }
            l.append(s)
        }
        return l
    }
}

/// Pure check: caption frames against each platform's `safeZone` and right action column (`Platform.safeZoneFinding`).
public enum SafeZoneCheck {
    public static func evaluate(captions: [CaptionFrame], graphics: [CaptionFrame] = [], platforms: [Platform], tolerance: Double = 0.0005) -> SafeZoneReport {
        let results = platforms.map { platform -> PlatformSafeZoneResult in
            var r = PlatformSafeZoneResult(platform: platform.id, violations: 0, top: 0, bottom: 0, left: 0, right: 0, actionColumn: 0,
                                           worstText: nil, worstStart: nil, worstOverflow: 0)
            for c in captions + graphics {
                let f = platform.safeZoneFinding(for: c.rect, tolerance: tolerance)
                let worst = f.worst
                guard f.isViolation else { continue }
                r.violations += 1
                if f.top > tolerance { r.top += 1 }
                if f.bottom > tolerance { r.bottom += 1 }
                if f.left > tolerance { r.left += 1 }
                if f.right > tolerance { r.right += 1 }
                if f.actionColumn > tolerance { r.actionColumn += 1 }
                if worst > r.worstOverflow {
                    r.worstOverflow = worst; r.worstText = c.text; r.worstStart = c.start
                }
            }
            return r
        }
        return SafeZoneReport(captions: captions.count, graphics: graphics.count, platforms: results)
    }
}
