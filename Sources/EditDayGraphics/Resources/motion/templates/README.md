# Motion page contract (ADR 0017)

A motion piece is one self-contained HTML page. `WebKitMotionRenderer` renders it offscreen, frame by frame, into
HEVC with premultiplied alpha at the project's size and fps. Templates live here as `<name>.html` plus
`<name>.params.schema.json`. Bespoke pages live in a project's `assets/motion/src/`.
`text-box.html` has no schema of its own: it draws the text cards with a width, an alignment, the centered place or a background or outline of their own, and
`text-card.html` the older ones. Do not change `text-card.html`: its bytes are in the cache names (ADR 0062).

## What the host provides
Injected at document start, before any page script runs:

```js
window.edHost = {            // frozen
  values,                    // template params (JSON, validated against <name>.params.schema.json)
  cues,                      // { name: seconds from the piece start }
  safeBox: { x, y, w, h },   // CANVAS pixels; all content must stay inside
  width, height, fps, duration,
  zoom,                      // 0.5 in a normal render on a Retina Mac, more in a larger export
  backdrop                   // "scrim" | "solid" | "none"; the page draws it (scrim = black 65 %, 300 ms fades)
}
```

## Editable settings
A template describes `values` in its schema file, and the cues it reads under `"cues"`; `eday motion templates` lists both. A bespoke page declares them itself, and `values` then always holds
every setting (defaults filled in). `eday set <id> values.lineWidth=12` and the app's inspector change them:

```html
<script type="application/json" id="ed-settings">
{ "lineWidth": { "type": "number", "title": "Line width", "default": 8, "minimum": 1, "maximum": 40 } }
</script>
```

Settings about the look have the same names in every graphic, templates and bespoke pages alike, so that they can be edited in
the same way everywhere. Use the ones that apply, also for new kinds of graphics, and add your own beside them:

| Name | Type | Meaning |
|---|---|---|
| `color` | string, `"format": "color"` | text and other main parts |
| `accentColor` | string, `"format": "color"` | the one part that stands out |
| `lineColor` | string, `"format": "color"` | drawn lines and outlines |
| `lineWidth` | number with `minimum` and `maximum` | their width in the page's own units |

Give each a `title`: that is its label in the app. `"format": "color"` shows a color well, a range a slider, `enum` a menu.

## What the page must define
```js
window.ed = { duration, fps, width, height, render(t) }   // render may return a Promise
```
- `render(t)` must be deterministic: the same `t` always gives the same pixels. Draw from `t`, `edHost.values` and
  `edHost.cues` only.
- The CSS viewport is exactly `width × height` CSS px, with 1 device pixel per CSS px. Keep `html` and `body`
  transparent; the renderer captures alpha.

## Virtual clock
- Time never runs on its own. `performance.now()`, `Date`/`Date.now()`, `requestAnimationFrame`,
  `setTimeout` and `setInterval` all follow the host clock.
- Per frame N the host does this:
  1. Sets t = N / fps.
  2. Fires the timers that are due.
  3. Flushes the rAF callbacks once.
  4. Awaits `ed.render(t)`. Zero-delay timers scheduled meanwhile still fire.
  5. Pauses every `document.getAnimations()` and seeks it to t. This covers CSS `@keyframes`, transitions and WAAPI.
  6. Forces layout, then takes the snapshot.
- Before frame 0 the host awaits `document.fonts.ready`. Use `font-family: ui-rounded` (SF Pro Rounded) for the
  caption look.

## Isolation and limits
- The page loads from a file URL and can read its own folder only.
- Every `http(s)`, `ws(s)` and `ftp` load is blocked, including `fetch`, images and fonts. Navigations away from
  `file:` are cancelled. Bundle what you need next to the page.
- Each frame (render plus snapshot) has a 10 s deadline, and loading has 20 s. A `render(t)` promise that never
  settles, or a crashed page, fails the render with `MotionError.timeout(frame:)` or `.page`. No partial file is
  left behind.
- No audio. Pieces have no sound track (PLAN §1).

## Style (PLAN §1, §5.4)
- Caption font: `ui-rounded` Semibold, with a thin dark outline.
- White strokes, and at most one muted accent.
- 250–400 ms ease-in-out fades and draw-ons, keyed to cues.
- No bounce, flash, shake or emoji spam.
