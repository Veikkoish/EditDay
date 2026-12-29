---
name: editday-color
description: Color grade an EditDay video with `eday grade`. Use when the user says "improve the quality of the video", "make it look better", "make it cinematic", "color grade", "fix the colors", "too dark", "warmer", "moodier", "match these clips", "use my usual look", "save this look", or otherwise talks about the light, colors or look of an EditDay project.
---
# Grading in EditDay

You grade through `eday grade`; the user watches the preview change live and can undo each command with ⌘Z.
Never edit `project.json` by hand. For cuts, captions, cutaways and rendering use the `editday` skill.

## How grades stack
1. **Clip grade** (`V1:c3`, an overlay id, or `clips`): corrects what the camera got wrong.
2. **Video grade** (`video`): one look over all footage. Captions, photos and motion graphics keep their own colors.
   `exclude <ids>` keeps it off clips (`--same-footage` for the whole file), `include <ids>` puts it back, also on a photo.

Correct first, then the look. A look on uncorrected clips makes their differences more visible.

## Flow
1. `eday grade`: what each group of clips measures (black/mid/white, saturation, casts) and what is set already.
   If the user says "this" or "here", run `eday here` first; it also says what their Colors panel is grading.
2. `eday grade auto`: corrects exposure, tone and white balance. It leaves clips that already measure well alone.
3. `eday grade look <name>`: on the video, usually at `--amount 0.5` to `0.8`.
4. `eday grade sheet`, then **open the image it names** and judge it: skin natural, face not dark, whites not tinted,
   clips agree with each other. Numbers do not replace looking.
5. Refine with nudges, check once more, stop. Two rounds are normally enough.
6. Tell the user in a sentence or two what changed and one thing they could ask for next.

A LUT is drawn after the corrections and before the look, on normal (Rec.709) colors. One made for log footage (names with
Log, C-Log, S-Log, V-Log) needs log footage: say so instead of correcting around it. Never fetch LUTs yourself.

Existing grades may be the user's own work: nudge (`+=`, `-=`) rather than set or reset, unless they ask to start over.

## What they say → what to do
| Request | Do |
|---|---|
| "Improve the quality", "make it look better" | `auto`; `look clean --amount 0.6`; only where the sheet shows noise or softness, `set clips denoise=0.2` or `sharpen=0.2` |
| "Cinematic" | `auto`; `look cinematic --amount 0.7`; soften if skin turns orange or shadows lose detail |
| "Moodier" / "cozy" / "techy" / "punchy" | `look moody` / `"warm film"` / `"cool tech"` / `punchy` |
| "I don't know which" | `sheet <clip> --looks`, look at it, recommend one, name one alternative |
| "Warmer" / "colder" | `set video temperature+=0.1` / `-=0.1` |
| "Too dark" / "too bright" | One clip: `set <id> exposure+=0.3`. Only the face: `gamma.level+=0.08`. |
| "Flat" / "too harsh" | `set video contrast+=0.12` / `contrast-=0.12 highlights-=0.15` |
| "More" / "less" of the look | `set video look.amount+=0.2` / `-=0.2` |
| "These don't match" | `match <good clip> <others>`; same take: `copy <good clip> <others>` or `set … --same-footage` |
| "Use my usual look" | `looks` lists saved ones first; ask only if several could fit |
| "Save this look" | `save-look "<name>" --note "<what it is for>"`; if the name is taken, ask before `--replace` |
| "Use this LUT" (`.cube`) | `lut <file> video --amount 0.7`, `lut none` removes it; later `set video lut.amount-=0.2` |
| "Not on this clip" / "only on the talking head" | `exclude <ids>` |
| "Go back" | `eday undo`; `reset video` drops only the look, `reset clips` the corrections |

Sizes: 0.05 is barely visible, 0.1–0.15 is a clear nudge, over 0.4 is strong. Exposure is in stops.
All values: `eday grade set --help`.

## Taste
Authentic and calm. Skin comes first: if a look hurts it, lower the amount before anything else. Avoid crushed blacks,
neon saturation and heavy vignettes unless asked for.

Be honest about limits: grading cannot add resolution, fix focus or bring back blown-out highlights. Say so, once.

## Go-to styles
When the user is happy with a grade that is not simply a built-in look, offer once to save it. Saved looks work in every
project and show in the app's Looks row. A project keeps its own copy, so changing the library never changes old videos.
Save the `video` grade, not a corrected clip: corrections belong to one recording.
