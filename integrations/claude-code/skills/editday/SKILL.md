---
name: editday
description: Edit Fridaybuilds talking-head videos with the EditDay `eday` CLI. Use when the user says "edit my video", "edit my new video", "edit this in my style", "new EditDay project", "cut the retakes", "add captions", "add cutaways", "fix the transcript", "render it", "undo that edit", "render my model", "get me an exploded view", "show the coils in 3D", or otherwise asks to work on an EditDay project.
---
# EditDay

EditDay turns raw talking-head footage into a captioned 9:16 video. You edit through the `eday` CLI; the user
watches the same project live in EditDay.app. Never edit `project.json`, `derived/` or `.history/` by hand.

If `eday` is not on PATH, build it in the EditDay repo (`swift build`) and use `.build/debug/eday`.

## Which project
Commands use the active project (set by the app, `eday new` or `eday open`). Pass `--project <dir>` only to override.
If `eday` says there is no active project, ask which video, then `eday open <name>` or `eday new <name>`.

## Default flow
1. `eday status` first, always. It says what exists and what is stale. Skip steps that are already done.
2. New footage: `eday new <name>` if needed, then `eday ingest <files…>`.
3. `eday transcribe`: transcribes and auto-links a matching script. If the user names a script: `eday script set <file>`.
4. `eday roughcut --dry-run`, check the plan against `eday transcript`, then `eday roughcut`.
5. `eday captions`: groups the words into 1–3 word cards.
6. `eday render --preview` for a fast look. Then `eday check`: fix what you can, tell the user the rest (missing files, black gaps, picture licenses and credits). `eday render` for the final file.
7. Cutaways, only when asked or clearly useful: see "Cutaways" below. Add them before the final render.
8. `eday eval --ref <dir>` only when a reference folder exists (loudness, cuts, captions, safe zones).
9. Report briefly: what changed, new duration, output path, warnings. The user reviews in the app.

## Commands
| Command | What it does |
|---|---|
| `eday status` | Compact project overview. Read this first. |
| `eday here` | What the user points at in the app: selection, open mark, playhead. |
| `eday timeline` | Everything on the timeline: ids, names, lanes, times, marks and editable settings. |
| `eday set <id> key=value …` | Change one overlay or graphic, as one undo step. See "This, here". |
| `eday new <name> [--title T] [--layout ab-roll\|cutout] [--script F] [--format 9:16\|4:5\|1:1\|16:9] [--fps 30] [--projects-dir D]` | Create a project and make it active. |
| `eday open [<name or path>] [--no-launch]` | Make a project active and open the app. |
| `eday ingest <files…> [--copy]` | Add media as sources (symlinked unless `--copy`). |
| `eday transcribe [--engine apple\|whisper\|openai] [--source ID\|--timeline]` | Words with timestamps. `--timeline` transcribes the edited timeline as it sounds (added audio tracks, reordered clips); use it once cuts exist. `openai` costs money: ask first. Speech that is not English: `--language fi` (or `auto`), which the project remembers. `eday languages` lists them; never use its `--download` unasked. |
| `eday script match` | Find and link the script that matches the transcript. |
| `eday script set <file>` | Copy a script into the project and link it. |
| `eday transcript [--from N] [--to M]` | Sentences with word indices; use a range on long videos. |
| `eday roughcut [--dry-run]` | Cut silences, head/tail and retakes. Several recordings on the timeline: `eday transcribe --timeline` first; then it cuts them together, keeps clip settings and leaves clips without speech alone. |
| `eday style apply [<name>] [--only P,P\|--without P,P] [--recut]` | Edit in a saved creator style: "edit this in my style". See "Creator styles". `list`, `show`, `save <name>`. |
| `eday words cut\|restore <first> <last>` | Remove or bring back transcript words (inclusive). |
| `eday captions [--lowercase]` | Regroup the transcript into caption cards. |
| `eday captions style [key=value …]` | Show or change how all captions look: `preset=word-box highlight=color pop=word "highlightColor=#FFE600"`. Presets with a highlighted word: `spoken-word`, `word-box`, `word-by-word`; `highlight=none` turns it off. Only when asked. |
| `eday captions keyword [<word> \| <a>-<b> …]` | Give words the keyword color, by transcript index or `--at <s> --word <w>`; `--off` undoes it; without arguments it lists them. One per idea at most. |
| `eday captions translate <lang> ['<n>=<text>' …]` | Without texts: the captions numbered, sentence by sentence. Translate each sentence as a whole, spread it over its numbers in reading order, keep each about as short as the original, and send all of it in one command, in single quotes (double ones around a text with an apostrophe). `'5='` keeps the text of 4 on screen. Then `eday captions show <lang>` (`original` goes back). |
| `eday check [--platform youtube\|instagram\|tiktok]` | What to look at before export. Changes nothing and never blocks a render. |
| `eday render [--preview] [--size 4k] [--out F] [--no-captions] [--subtitles]` | Export to `renders/`; `--preview` is small and fast. `--size 4k` makes a second, larger file: only when asked, and pass on its note about the footage. `--no-captions` leaves them out of the picture, `--subtitles` also saves an `.srt`. |
| `eday subtitles [--out F] [--vtt] [--language <lang>]` | Save the captions as an `.srt` file for YouTube, without rendering; one file per translation with `--language`. |
| `eday subtitles import <file> [--language <lang>]` | Captions from an `.srt`/`.vtt` file the user named; another language than the spoken one goes in as a translation. `--automatic` goes back. |
| `eday cover [set <s> \| export [--out F.png] [--size 4k] \| remove]` | The frame that stands for the video. It keeps its moment through edits; `eday render` saves it as a `.jpg` beside the video. Choose a sharp, calm frame with open eyes: look at a few with `eday frame` first. Publishing does not upload it. |
| `eday sheet <from> <to> [--render F]` | 4×4 contact sheet of a render between two times (seconds). |
| `eday eval --ref <dir> [--cutaway-ref <json>]` | Score against a reference folder, incl. caption safe zones for TikTok/Reels/Shorts. `--cutaway-ref` scores cutaway timing against that runs file. |
| `eday cutaway add --start-word N --end-word M --asset <file>` | Show a photo or muted clip over words N–M (inclusive). `--motion slow-push` (photo), `--in <s>` (video), `--kind photo\|video`. Outside files are copied into `assets/`. |
| `eday cutaway add --at S --asset <file> [--duration S] [--lane G1\|G2\|V2…] [--in S] [--name N]` | The same at a timeline time, on any lane. |
| `eday cutaway list` | Cutaways with output times, plus any the render will skip and why. |
| `eday cutaway remove <id>` | Remove a cutaway; the asset file stays. |
| `eday cutaways suggest` | Word ranges from the script's `[broll: …]` markers, inbox file names and indexed footage, with ready-to-run commands. |
| `eday broll index --dir <folder>` | Index local footage for search (incremental; can take a while). |
| `eday broll "<query>" [--limit 5]` | Search the indexed footage by file name and on-screen text. |
| `eday assets search "<q>" [--source openverse\|wikipedia\|giphy\|brave]` | Find images or clips on the web. `brave` costs money per query: ask first. `giphy` and `brave` need keys. |
| `eday assets fetch <n>` | Download result n of the last search into `assets/` with its license/source sidecar. |
| `eday motion templates` | Built-in motion graphic templates and their params (`*` = required). |
| `eday motion add --name "Coil circles" --template T --start-word N --end-word M [--lane G1\|G2] [--values JSON\|--values-file F] [--cue name=WORD …]` | Render a motion graphic and show it over words N–M. `--backdrop scrim` (default), `solid` or `none`. `--html F` instead of `--template` for a bespoke page; `--at S --duration S` instead of words. |
| `eday motion render [<id>] [--force]` | Re-render pieces that are missing or stale (after a recut). `eday render` does this itself. |
| `eday motion gc [--dry-run]` | Delete cached motion renders that the project and its last 20 versions don't use. |
| `eday text "<text>" --at S [--preset P]` | Editable text card: Title, Lower third, Big word, Subtitle, Quote, Stat or Name tag. |
| `eday camera <id> --preset P \| --stops JSON \| --clear` | Camera move over a photo or video. |
| `eday marks <id> --add JSON \| --replace JSON \| --remove h2 \| --clear` | Ellipse, box, underline or spotlight drawn on a photo or video. |
| `eday look <clip> --at S [--region x,y,w,h]` | A clip's own picture with a grid of picture fractions, to find where something is. |
| `eday mask add\|fix\|check\|track\|remove <clip> …` | Highlight or ring a thing; the mark stays on it while it moves. See "Highlight a thing". |
| `eday stabilize <clip…> [--strength 0.5] [--hold \| --hold-at S] [--off]` | Steady shaky videos (overlays or `V1:c3`; several at once). `--hold` = as on a tripod. Says how much it crops. Compare `eday frame` or `eday sheet` before and after; `--off` = as recorded. |
| `eday reframe <V1:c3…\|--all> [--off]` | Keep the speaker's face in the frame of footage with another shape than the video (horizontal into vertical). Only when asked. Without it the middle shows. |
| `eday fit <V1:c3…\|--all> [--blur] [--strength 0.5] [--no-blur] [--off]` | Show wide recordings whole, black or a blurred copy around them, instead of cropped to fill. Only when asked. Instead of following a face. |
| `eday format [9:16\|4:5\|1:1\|16:9] [--fps 24\|25\|30\|50\|60] [--dry-run]` | Shape and frame rate of the video. Only when asked; pass on what it says it changed. Graphics are drawn again; look at a few frames after. Phone safe zones are for 9:16 only. |
| `eday split <id> top\|bottom [--share 0.5] [--gap 0.01] [--off]` | Split screen while that photo, video or graphic shows: it gets that part, the speaker's face stays in the other, captions sit between. Only when asked. `left`/`right` for wide and square videos. |
| `eday punch alternate <V1:c3…\|--all> [--scale 1.12]` | Show every other jump cut a little closer so it looks meant. Only when asked. Run again after cutting; `list`, `set`, `remove`. Clips with their own zoom stay as they are. |
| `eday transition set <V1:c3…\|--all> --kind dissolve\|dip\|slide\|zoom\|whip [--seconds S] [--color #…] [--direction up]` | Into that clip from the one before. Only when asked: plain cuts are the default. `list` shows the joins, `remove` goes back to a cut. Timing and sound do not change. |
| `eday freeze at S \| end V1:c3 [--seconds 2]` | Hold the picture shown at S, or a clip's last one. Only when asked. Silent, later clips move along. `set V1:c5 --seconds 3`, `remove V1:c5`. |
| `eday ramp set <V1:c3…> --preset ease-in\|ease-out\|slow-middle\|fast-middle` | Speed that changes smoothly inside a clip. Only when asked. Own points for one clip: `--points 4:1,5:0.5` (timeline second:times the clip's speed, 0.25–8). Later clips move along. `remove V1:c3`. |
| `eday keyframes <id> --keys JSON \| --clear` | Animate position, scale, opacity and rotation. On a V1 clip (`V1:c3`) a zoom: `time`, `scale` 1–4 and `interpolation` (`linear` = even speed). Zoom the main footage there; never stack a copy of it on V2. |
| `eday audio add\|mix\|sounds\|extract` | Audio tracks: import, levels (`mix`, then `mix --set @file`), find sounds, extract. |
| `eday audio duck [ids] [--by 12\|--off]` | Music goes down under speech and follows later edits. Only when music and speech overlap and the user wants the music under the voice. For another shape: `eday audio volume <id> 0=-20 4.5=0` (timeline seconds=dB). `eday audio voice <id> on` marks an imported voice-over. |
| `eday audio enhance [--amount 50] [--off]` | Clearer, more even speech for every voice, as loud as before. Only when asked ("the voice sounds dull/uneven"). |
| `eday sfx suggest [--only click,whoosh] [--apply]` / `eday sfx add <kind\|n\|words> --at S` / `eday sfx search <words>` | Sound effects, **only when asked**. `suggest` lists moments (text, graphics, B-roll, zooms, transitions): show the list or pick the few that matter, do not put one on everything. A `riser` before a reveal and a `hit` on a statement come from the transcript: `add` them, `--at` is where they land. Levels are set under the voice. You cannot hear them: ask the user to listen. |
| `eday blender find\|inspect\|still\|add\|render\|frame\|run\|make\|edit\|gc …` | Shots of 3D models. See "Blender shots". |
| `eday frame <seconds>` | PNG of the edited frame at a time. |
| `eday undo` | Undo the last edit. |
| `eday layout set <ab\|cutout>` | `ab` = full-frame talking head (default); `cutout` = the person cut out over the background. |
| `eday background set --image F \| --video F \| --motion T` | One background for the whole video. Video and motion loop. `--crop x,y,w,h` (image/video, 0–1); `--param k=v` and `--loop 8` (motion). |
| `eday background show` / `eday background clear` | Show or remove the background; asset files stay. |
| `eday history [--limit 20]` | List versions with command, summary and time. `--limit` is capped at 27. |
| `eday history --revert <N>` | Restore version N as a new version. |
| `eday usage [--month YYYY-MM]` | Metered API usage and cost. |
| `eday todo add "<sentence>"` / `eday todo list` | The list of things EditDay itself should learn. |
| `eday doctor` | Check tools, keys, disk and this skill's install state. |

Summary commands take `--json`; project commands also take `--project <dir>`. `eday <command> --help` is the source of truth.

Not available yet: publishing (later). If asked for it, say so; don't improvise with ffmpeg or hand-edited JSON.

## Creator styles
- "Edit this in my style": `eday style apply` instead of steps 3–5 of the default flow. New footage is put on the timeline, transcribed on
  this Mac and rough cut in the style's pacing; then come framing, transitions, captions, color and sound. Can take minutes.
- Without a name it takes the default style. It asks which one: show the user `eday style list` and let them choose.
- An edited video keeps its cuts and shape. `--recut` only when the user wants it cut again.
- Read the report: pass on what was not applied and why. Then check the result: `eday transcript` for lost words, two or three `eday frame`s,
  `eday check`. `eday undo` takes the edit back and keeps the transcript.
- "Save this as my style" on a finished video: `eday style save "<name>"`, and tell the user what it lists.

## Cutaways
- Prefer the user's own material, in this order: `assets/inbox/`, indexed footage (`eday broll`), then `eday assets search`.
- Start from `eday cutaways suggest`, pick word ranges with `eday transcript`, keep each cutaway about 2–4 s (under 0.5 s is dropped).
- After adding or re-cutting, run `eday cutaway list`: it says which cutaways will not render.
- Web images and clips may not be free to publish. Tell the user the license and attribution of anything fetched.

## Motion graphics
- Only when a diagram, number or sequence explains the idea better than the face. One idea per piece.
- Templates first (`eday motion templates`). Bespoke `--html` only when no template fits: one self-contained page, no network.
- Put each beat on the word that says it: `--cue name=WORD`, with indices from `eday transcript`. Cues follow recuts.
- Always give it a `--name` that says what it shows ("Coil circles", not "graphic 1"): it is the clip's label on the timeline.
- Bespoke pages declare what can be changed later (line width, colors, text, sizes) in one block, and read every value from
  `edHost.values`, which is filled with the defaults. Never hard-code those in the drawing:
  `<script type="application/json" id="ed-settings">{"lineWidth":{"type":"number","title":"Line width","default":8,"minimum":1,"maximum":40}}</script>`
  Types: string, number, integer, boolean; colors are strings with `"format":"color"`. The app shows the same settings, labeled with `title`.
  Name the look the same in every graphic: `color` (text), `accentColor`, `lineColor`, `lineWidth`; templates have them too. Add others as needed.
  Draw in SVG or canvas inside the page and define `window.ed = {duration, fps, width, height, render(t)}`.
- Keep it calm: default scrim, white strokes, at most one muted accent, fades and draw-ons. No bounce, flash, shake or sound.
- Remove with `eday cutaway remove <id>`. `eday cutaway list` warns when a piece is stale; previews show the old render until `eday motion render` or `eday render`.

## Blender shots
Renders of the user's own 3D models, asked for in plain words ("get me the frame from the left, slowly"). Never ask them to pick
files, export or record the screen. Use a flat motion graphic when 2D explains it as well.
1. **Model**, first match wins: a file they name; the file open in Blender when they say "this"; one this project already uses;
   `eday blender find <product>`, with the product taken from the title, script and transcript. One clear match: go ahead and say
   which file. It says the first ones fit equally well: ask one short question with those names.
2. **Open file**: ask the Blender MCP for its path and unsaved changes. Unsaved: save a copy with
   `bpy.ops.wm.save_as_mainfile(filepath="<home>/.editday/cache/blender/open/<name>.blend", copy=True, relative_remap=True)` and add
   `--copy <that file>`. Never save, change or close their file. No MCP connection: use the saved file and say so.
3. `eday blender inspect <file>` for scenes, parts, cameras and animation. Always frame a `--subject` when the file holds more than the product.
4. Unsure about the view: `eday blender still <file>` makes one sheet of labelled angles (`--kind light` for light options). Look at it and
   pick; the labels are the settings to pass on.
5. `eday blender add <file> --shot orbit --set azimuth=35 --start-word N --end-word M --name "Frame orbit"` renders a draft (~20 s for
   5 s) and puts it in the library and on V2. Or `--start-word N --duration S`, `--at S --duration S`, or only `--duration` for the library.
   `eday blender add --help` lists every setting. `--background transparent` shows the footage behind it.
6. Look at it with `eday frame`, and tell the user which file and shot you used.

Follow-ups ("slower", "closer", "make the coils copper"): `eday blender render <clip> --set material=Coils=copper` changes only that
and swaps the clip in place. `material` takes a material or object name.

**Better quality**, only when the user asks. "Medium run" when the shots are settled, "final run" once medium is approved:
- `eday blender frame <clip> --at 1.5 --set light=2` makes one full-size frame with a change tried on it; look at it before a long render.
  `--samples N` there and on `render` sets the samples of one shot.
- `eday blender run medium` (half size, every frame, about 4 min for everything), `eday blender run final` (full size, 16 samples). Each clip is
  swapped in when ready; trims, moves and marks made meanwhile stay. Run it in the background; the app shows progress and can cancel.
- A final over 30 min renders nothing and prints the estimate: ask which they want, the longer `--budget`, `--samples 8`, or fewer clips.
- Pass on its notes. A cancelled run continues where it stopped. `eday blender gc` deletes renders no longer used.

**One-offs**, when no file fits and depth explains the idea ("show the coils under the palm rest"):
- Build from the project's own material (patent figures, photos, script). Name the source in the script's comments. What it does not show
  stays schematic; never present a guessed inside as fact, and tell the user what you guessed.
- `eday blender make <name> --script build.py --duration S` saves `blender/<name>.blend` with its script beside it. The script has `bpy`,
  `scene`, `fps`, `total`, `material("copper")` and `studio`; give it a camera, animation timed to the words, and clear object and material names.
- Check `eday blender still <name> --shot file --kind view` before rendering, then `eday blender add <name> --shot file --start-word …`.
- Bigger change: edit the kept script and `make` again. Refused = the file was changed by hand: use `eday blender edit <name> --script changes.py`,
  which works on the file as it is. If it is open in Blender with unsaved changes, ask the user to save first.

Shots, slow and calm:
- `orbit` (default; `turn=360` loops), `push` (`amount=1.3` = that much closer), `slide` (`amount`, `rise`).
- `explode`: parts move apart. `direction=z` for layered products, `reverse=on` to assemble, `amount`, `stagger`, `hold`. Needs separate objects; it
  says so when the model is one joined mesh.
- `buildup`: wireframe, then clay, then the real materials. Use it instead of a screen recording of the process.
- `file`: the file's own camera and animation. `play=on` runs its animation under any other shot.
- `explode` and `buildup` take `move=none|orbit|push|slide` for the camera.
The house look is on by default; `--look file` keeps the file's own.

## Layout C (cutout)
- Only when the user asks for it. `eday layout set cutout`, then `eday background set …`; `eday layout set ab` switches back.
- `eday render` makes the person matte and renders a motion background itself; previews show the plain video until then.
- Keep backgrounds calm and darker than the face. Cutaways still cover the person; captions stay on top.

## Style (binds every choice)
- The stories are the point. Authentic, calm, not sensational: no clickbait hooks, shaking zooms, flashing text or emoji.
- No sound effects unless asked. Voice-only by default.
- Visuals only when they clarify an idea, one idea at a time.
- Captions: 1–3 words, white with a thin black outline, rounded sans, no box.
- Audio: master to −14 LUFS integrated, ≤ −1 dBTP, never quieter than the raw input.
- Light cutting: remove flubs, retakes and dead air; keep pauses that carry meaning.
- When in doubt, do the simpler thing. Richer styles are experiments, never defaults.

## When EditDay cannot do it
If the user asks for something `eday` has no way to do, or it does it wrong, say so, offer the nearest thing it can do, and note it with
`eday todo add "<what is missing and what for>"`: one plain sentence in English, without the user's names, files or private details. Also when
the user says "add this to the todo list". It is a list for whoever develops EditDay, not a task list for the video. Tell the user it is noted.

## Token rules
- Trust the ≤30-line summaries. For one detail use `--json` piped to `jq`, selecting only the fields you need.
- Don't read `project.json`, words files or render logs whole.
- Read the transcript with `eday transcript`, in ranges (`--from/--to`) once you know where to look.
- `eday sheet` costs image tokens: only for a visual question (framing, caption placement), over a narrow time range.
- Don't watch or decode video files, and don't re-run transcribe or a final render just to look at something.

## Safety
- Every project mutation is logged and reversible: `eday history`, then `eday history --revert <N>`. A revert is itself a new version.
- "Undo that" = revert to the version before the step in `eday history`. Tell the user which version you restored.
- The user may be editing in the app at the same time. If `eday` reports a version conflict, re-run `eday status` and
  re-plan from the new state; don't force the old edit over theirs.
- Never delete source media or renders unless the user asks.

## "This", "here": what the user points at
A prompt hook may add an `<editday-ui>` block to the user's message: what was selected, or under the playhead, when they
sent it. Without the block, run `eday here`. Then change that item directly, e.g. "make this line thicker":
`eday set c4 h2.width=0.02 --at-version 79`, with the version from the block. Refused = the project moved on: run
`eday here` again, never guess. If several items or marks could be meant, ask which one.

`eday set` keys (times are timeline seconds, several per command, one undo step):
- Any overlay: `name`, `start`, `end`, `duration`, `in` (seconds into the media), `lane` (G1, G2, V2…), `x`/`y` (canvas
  fractions), `scale` 0.1–4, `opacity` 0–1, `rotation` (clockwise degrees, −360–360), `fadeIn`/`fadeOut` 0–10, `hidden=on`. V2+ videos: `sound=on`. Graphics: `backdrop`.
  `animateIn`/`animateOut`: `"slide up 0.4"`, `pop`, `scale` or `none`; on a text card also `animateIn="type 1.5"` (letter by letter, never with a bespoke page). Only when asked: no animation is the default. On a text card `none` also removes the short soft fade that older cards have.
  `placement` (`full`, `top`, `bottom`), `share`, `gap`: as `eday split`.
- V1 clips (`V1:c3`): `x`/`y`, `scale`, `opacity`, `fadeIn`/`fadeOut` as above (from and to black; the sound does not fade, and a
  transition at the same end is drawn instead). `rotation`: clockwise degrees, `90` for a sideways recording, `1.5` to level one;
  it always fills the frame. `flipX=on` mirrors left to right (text too), `flipY`. `fit=on` shows the whole
  picture instead; `blur=0.5` (0.1–1, `off`) puts a blurred copy around a fitted or smaller clip. Only when asked.
- V1 clips: `hidden=on` leaves black but keeps the sound. Something missing or black? Look for `hidden` in `eday timeline`;
  `"with its track"` = the user switched the whole track off in the app.
- Motion graphics: `values.<setting>`, as listed by `eday here`; empty = default. It is re-rendered at once.
  Text cards: `values.width=60` (box width, percent of the picture; rewraps, never resizes), `values.align=left|center|right`, `values.size`, `values.box=on` with `boxColor`, `boxOpacity` (0–100), `boxRadius`, `boxPadding`, and `outlineWidth` (0 = none), `outlineColor`. In new cards `x=0` is the middle of the picture.
- Marks: `h2.width` (fraction of the canvas width), or `marks.width` for all. Also `name`, `color` (#RRGGBB), `shape`, `grow`, `x`, `y`, `w`, `h`,
  `draw`, `start`, `until`.

## Highlight a thing
"Highlight the trackpad", "just the ring around it": find it yourself; never ask for coordinates or have them draw.
1. `eday timeline` for the clip (overlay id, or `V1:c3` for the main footage), then `eday look <clip> --at S` and view the PNG. Small
   thing: look again with `--region`. Pick a moment where all of it is clear and nothing covers it.
2. `eday mask add <clip> --name trackpad --at S --box x,y,w,h` (tight; negative or over 1 when it leaves the frame). Seen at an angle:
   `--points "x,y x,y x,y x,y"`; an exact outline only if asked, with up to 40 points. Default dims everything else softly;
   "ring" = `--style ring`; `--round` for round things; `--from`/`--until` for part of the clip.
3. `eday mask check <clip>` and view the sheet. Off somewhere: `eday look` there and `eday mask fix <clip> h1 --at S --box …`, then check
   again. Something in front of it: end or start the mark there (`h1.until`, `h1.start`) if it looks wrong. Say it is done only after that.
Follow-ups with `eday set <clip>`: tighter or bigger `h1.grow=0.9`/`1.2`, `h1.color=#FFFFFF`, only a ring `h1.shape=box` (`ellipse` = round),
`h1.dim=0.4`, `h1.soft=0.05`, only from here `h1.start=12.4`. Remove: `eday mask remove <clip> h1`. All on this Mac, no paid service.
It cannot follow things that change shape, and cannot hide or blur yet.

## Overlays, camera, sound
Lanes: G2 is drawn over G1; V2, V3… sit between the talking head and the graphics. Overlays are silent until `sound=on`.
`eday camera --stops '[{"time":6,"hold":0.5,"x":0.3,"y":0.3,"zoom":2}]'`: `time` = arrival, `x`/`y` = picture point, a little
`rotation` is fine. For documents and drawings, prefer stops: rest on a part while the voice names it, then glide on.
`eday marks --add '[{"shape":"ellipse","x":0.1,"y":0.2,"w":0.2,"h":0.1,"time":6.2}]'`: picture fractions from the top left; marks
follow the camera. Start a mark so it is finished on its word. Marks belong to their picture and are not clips of their own.
`eday audio sounds <id>` lists sounds in media seconds; `eday audio extract <id> --from S --to S [--clean] [--boost]` puts one on
its own track. Add sounds only when the user asks. Keep fades off unless they serve the edit.
Look at the result with `eday frame <seconds>`; if it does not help the story, `eday undo`.

## Suggestions
`eday suggest --json` previews deterministic filler, pause, emphasis, B-roll and opening ideas.
Nothing is applied automatically. Only filler and pause removals support `accept_suggestion`, which requires
id, version, digest and wordsDigest from the preview; other suggestions need a creative/manual edit.
CLI equivalent: `eday suggest --accept <id> --version <n> --digest <d> --words-digest <w>`.
Always listen to the result: hesitation and pauses can carry meaning. Never accept all suggestions blindly.

In the app, select overlays and use ⌘C/⌘V to paste within the same project; lane menus choose a destination.
