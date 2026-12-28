# EditDay UI design rules

Read only for UI work in `App/EditDay/Views`. Goal: calm, native, consistent. Authentic, quiet, no flash.
Derived from a survey of current views, which use ~10 spacings, 6 radii and 4+ ad-hoc font sizes. That scatter is the "choppy" feel. Converge, don't add.

## Brief for the `frontend-design` skill
The skill pushes distinctive, risk-taking design; its own rule says the brief wins. This file is the brief: a native macOS video editor for the Mac, calm and utilitarian, one memorable thing at most (the timeline). Use the skill for craft (type hierarchy, restraint, copy, self-critique), not for novelty. Tokens below override any aesthetic it suggests. Ignore its web-only parts (hero, CSS, fonts).

## Tokens (use only these; add new ones here first)
- **Spacing:** 4, 8, 12, 16, 24. Nothing else (no 2/3/5/6/10/14/20). Tight icon gaps may use 4.
- **Radius:** 4 (chips, timeline blocks), 8 (buttons, fields, cards), 12 (sheets, large panels). Nothing else.
- **Type** (system font only, SF; no custom UI fonts):
  - Section title: `.headline`
  - Body / labels: `.callout` or `.body`
  - Secondary / metadata: `.caption` + `.secondary`
  - Timecodes and numbers: `.caption.monospacedDigit()`
  - Do not use `.system(size:)` for UI chrome. Fixed sizes only inside the video canvas or timeline glyphs.
- **Color:** semantic only. `.primary`/`.secondary`/`.tertiary` for text, `Color.accentColor` for selection and primary action, `.red` destructive/error only, `.orange` warning only, `.green` success only. Surfaces use system materials or `Color(nsColor: .windowBackgroundColor)` / `.controlBackgroundColor`. No raw `Color(white:)` and no ad-hoc hex: surfaces come from `Surface.canvas/panel/raised/line/accent` in `Views/DesignTokens.swift` (cool near-black ladder, adaptive light/dark).
- **Opacity ramp** for fills: 0.08 hover, 0.15 selected, 0.25 pressed or active. Same ramp everywhere.
- **Motion:** `.easeInOut(duration: 0.15)` for hover/selection; `.snappy` for layout. Nothing bouncy, nothing over 0.25s. Honor reduce-motion.

## Layout
- The preview is as wide as the video's shape wants (`EditorLayout.previewIdeal`): a phone for 9:16, the plain video otherwise. The left panel gives the room.
- Align everything to the spacing scale; panel inner padding 12, between sections 16, between related controls 8.
- Left-align text and labels in panels; numbers right-aligned in a fixed column.
- One primary action per view (`.borderedProminent`); the rest `.bordered` or plain. Never two accent-filled buttons side by side.
- Icons: SF Symbols, one weight (`.regular`), size follows the text style they sit beside. Toolbar icon buttons have a 28×28 hit area.
- Dividers over boxes: separate groups with space and a `Divider`, not nested rounded rectangles.
- Don't nest more than one card level.

## States (every interactive element)
Default, hover (0.08 fill), pressed, selected (accent 0.15 fill + accent text/icon), disabled (`.disabled` dims, no custom gray), focus ring left to the system. Add `.help("…")` tooltips to icon-only buttons.

## Do / don't
- Prefer system controls (`Button`, `Toggle`, `Picker`, `Slider`, `Form`, `Table`) over custom drawn ones. Custom only where the timeline demands it.
- Reuse components from `Views/Controls.swift` and `AppChrome.swift` before writing a new one; put new shared pieces there.
- No gradients, glows, drop shadows heavier than the system's, or colored backgrounds for decoration.
- Exception, functional color: in the Colors panel the hue ring, the temperature and tint tracks and the scopes show the color a control changes. Nothing else there is colored.
- Empty and error states: one short sentence, `.secondary`, optional single action. No illustrations.
- Support light and dark. Verify both in snapshots; test with long names and empty data.

## Review loop (required for any UI change)
1. `--snapshot <view> <png> --project <dir>` (≤1024 px). Add `--native` for views with sliders, switches, text fields or scroll views.
2. Check against this file: spacing/radius/type from the tokens only, one primary action, all states handled, alignment on the grid.
3. Fix, re-snapshot once. Done. Note unfixed inconsistencies in the PR.

## Migration debt (don't mass-refactor; fix when touching a view)
Replace scattered values with the tokens above as views are edited. A shared `DesignTokens.swift` (spacing/radius enums) is the intended home once approved; adding one is a Medium change.
