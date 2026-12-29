import EditDayCore
import EditDayPipeline
import SwiftUI

extension SnapshotKind {
    /// Made-up styles (`--select save`, `report` or `empty`; with `--native`).
    @MainActor
    static func styles(_ project: ProjectModel, _ select: String?) -> AnyView {
        var parts = StyleParts(), framing = StyleFraming(), look = CaptionStyle.default, mix = ProjectAudio(), grade = ColorAdjust()
        parts.pacing = StylePacing(before: 0.08, after: 0.12, longestPause: 0.45)
        (framing.picture, framing.punchIn, framing.punchInScale) = (StyleFraming.face, StyleFraming.alternate, 1.12)
        parts.framing = framing
        parts.transitions = StyleTransitions(every: 0, transition: nil)
        look.highlight = .box
        parts.captions = CaptionDefault(preset: "default", style: look)
        grade.saturation = 0.1
        parts.color = grade
        (mix.camera.gainDB, mix.loudness) = (-3, -14)
        parts.audio = StyleAudio(mix: mix, duck: AudioDuck(by: 12))
        let styles = [CreatorStyle(name: "My style", parts: parts), CreatorStyle(name: "A style with quite a long name for long videos", parts: parts)]
        let current = project.content.inputs.project, usual = ApplyStyle.usualParts(for: current)
        switch select {
        case "save":
            parts.transitions = nil
            return AnyView(SaveStyleSheet(model: StylesModel(styles: [], parts: usual, draft: parts), name: "My style", asDefault: true).background(Surface.panel))
        case "report":
            let items: [StyleReport.Item] = StylePart.allCases.map { part in
                parts.summary(part).map { .init(part: part, applied: $0) } ?? .init(part: part, note: "the style says nothing about it")
            }
            let steps = ["put 2 clips on the timeline, in the order they were added", "heard 184 words, English"]
            return AnyView(StyleReportSheet(report: StyleReport(style: "My style", version: 3, steps: steps, items: items, changed: true)).background(Surface.panel))
        case "empty":
            return AnyView(EditInStyleSheet(model: StylesModel(styles: [], parts: usual), project: current).background(Surface.panel))
        default:
            return AnyView(EditInStyleSheet(model: StylesModel(styles: styles, parts: usual), project: current).background(Surface.panel))
        }
    }
}
