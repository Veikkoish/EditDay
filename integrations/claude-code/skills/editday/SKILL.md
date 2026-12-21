---
name: editday
description: Edit Fridaybuilds talking-head videos with the EditDay `eday` CLI. Use when the user says "edit my video", "edit my new video", "new EditDay project", "cut the retakes", "add captions", "add cutaways", "fix the transcript", "render it", "undo that edit", or otherwise asks to work on an EditDay project.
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
6. `eday render --preview` for a fast look, `eday render` for the final file.
7. Cutaways, only when asked or clearly useful: see "Cutaways" below. Add them before the final render.
8. `eday eval --ref <dir>` only when a reference folder exists (loudness, cuts, captions, safe zones).
9. Report briefly: what changed, new duration, output path, warnings. The user reviews in the app.

## Commands
| Command | What it does |
|---|---|
| `eday status` | Compact project overview. Read this first. |
| `eday new <name> [--title T] [--layout ab-roll\|cutout] [--script F] [--projects-dir D]` | Create a project and make it active. |
| `eday open [<name or path>] [--no-launch]` | Make a project active and open the app. |
| `eday ingest <files…> [--copy]` | Add media as sources (symlinked unless `--copy`). |
| `eday transcribe [--engine apple\|whisper\|openai] [--source ID\|--timeline]` | Words with timestamps. `--timeline` transcribes the edited timeline as it sounds (added audio tracks, reordered clips); use it once cuts exist. `openai` costs money: ask first. |
| `eday script match` | Find and link the script that matches the transcript. |
| `eday script set <file>` | Copy a script into the project and link it. |
| `eday transcript [--from N] [--to M]` | Sentences with word indices; use a range on long videos. |
| `eday roughcut [--dry-run]` | Cut silences, head/tail and retakes. |
| `eday captions [--lowercase]` | Regroup the transcript into caption cards. |
| `eday render [--preview] [--out F]` | Export to `renders/`; `--preview` is 540×960 and fast. |
| `eday sheet <from> <to> [--render F]` | 4×4 contact sheet of a render between two times (seconds). |
| `eday eval --ref <dir> [--cutaway-ref <json>]` | Score against a reference folder, incl. caption safe zones for TikTok/Reels/Shorts. `--cutaway-ref` scores cutaway timing against that runs file. |
| `eday cutaway add --start-word N --end-word M --asset <file>` | Show a photo or muted clip over words N–M (inclusive). `--motion slow-push` (photo), `--in <s>` (video), `--kind photo\|video`. Outside files are copied into `assets/`. |
| `eday cutaway list` | Cutaways with output times, plus any the render will skip and why. |
| `eday cutaway remove <id>` | Remove a cutaway; the asset file stays. |
| `eday cutaways suggest` | Word ranges from the script's `[broll: …]` markers, inbox file names and indexed footage, with ready-to-run commands. |
| `eday broll index --dir <folder>` | Index local footage for search (incremental; can take a while). |
| `eday broll "<query>" [--limit 5]` | Search the indexed footage by file name and on-screen text. |
| `eday assets search "<q>" [--source openverse\|wikipedia\|giphy\|brave]` | Find images or clips on the web. `brave` costs money per query: ask first. `giphy` and `brave` need keys. |
| `eday assets fetch <n>` | Download result n of the last search into `assets/` with its license/source sidecar. |
| `eday motion templates` | Built-in motion graphic templates and their params (`*` = required). |
| `eday motion add --template T --start-word N --end-word M [--values JSON\|--values-file F] [--cue name=WORD …]` | Render a motion graphic and show it over words N–M. `--backdrop scrim` (default), `solid` or `none`. `--html F` instead of `--template` for a bespoke page. |
| `eday motion render [<id>] [--force]` | Re-render pieces that are missing or stale (after a recut). `eday render` does this itself. |
| `eday motion gc [--dry-run]` | Delete cached motion renders that the project and its last 20 versions don't use. |
| `eday layout set <ab\|cutout>` | `ab` = full-frame talking head (default); `cutout` = the person cut out over the background. |
| `eday background set --image F \| --video F \| --motion T` | One background for the whole video. Video and motion loop. `--crop x,y,w,h` (image/video, 0–1); `--param k=v` and `--loop 8` (motion). |
| `eday background show` / `eday background clear` | Show or remove the background; asset files stay. |
| `eday history [--limit 20]` | List versions with command, summary and time. `--limit` is capped at 27. |
| `eday history --revert <N>` | Restore version N as a new version. |
| `eday usage [--month YYYY-MM]` | Metered API usage and cost. |
| `eday doctor` | Check tools, keys, disk and this skill's install state. |

Summary commands take `--json`; project commands also take `--project <dir>`. `eday mcp` reserves stdout for newline-delimited protocol messages. `eday <command> --help` is the source of truth.

Not available yet: publishing (later). If asked for it, say so; don't improvise with ffmpeg or hand-edited JSON.

## Cutaways
- Prefer the user's own material, in this order: `assets/inbox/`, indexed footage (`eday broll`), then `eday assets search`.
- Start from `eday cutaways suggest`, pick word ranges with `eday transcript`, keep each cutaway about 2–4 s (under 0.5 s is dropped).
- After adding or re-cutting, run `eday cutaway list`: it says which cutaways will not render.
- Web images and clips may not be free to publish. Tell the user the license and attribution of anything fetched.

## Motion graphics
- Only when a diagram, number or sequence explains the idea better than the face. One idea per piece.
- Templates first (`eday motion templates`). Bespoke `--html` only when no template fits: one self-contained page, no network.
- Put each beat on the word that says it: `--cue name=WORD`, with indices from `eday transcript`. Cues follow recuts.
- Keep it calm: default scrim, white strokes, at most one muted accent, fades and draw-ons. No bounce, flash, shake or sound.
- Remove with `eday cutaway remove <id>`. `eday cutaway list` warns when a piece is stale; previews show the old render until `eday motion render` or `eday render`.

## Layout C (cutout)
- Only when the user asks for it. `eday layout set cutout`, then `eday background set …`; `eday layout set ab` switches back.
- `eday render` makes the person matte and renders a motion background itself; previews show the plain video until then.
- Keep backgrounds calm and darker than the face. Cutaways still cover the person; captions stay on top.

## Style (binds every choice)
- The stories are the point. Authentic, calm, not sensational: no clickbait hooks, shaking zooms, flashing text or emoji.
- No sound effects. Voice-only by default.
- Visuals only when they clarify an idea, one idea at a time.
- Captions: 1–3 words, white with a thin black outline, rounded sans, no box.
- Audio: master to −14 LUFS integrated, ≤ −1 dBTP, never quieter than the raw input.
- Light cutting: remove flubs, retakes and dead air; keep pauses that carry meaning.
- When in doubt, do the simpler thing. Richer styles are experiments, never defaults.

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

## Local agent tools
Run `eday mcp --project /absolute/project` as a stdio subprocess. Protocol version: 2024-11-05.
Initialize, send `notifications/initialized`, then use `tools/list` and `tools/call`.
No network model is called: `transcribe` uses local whisper. There are no publish tools.
`roughcut` previews by default. Applying it requires the version and digest returned with that preview.
`status` returns version, digest, wordsDigest, paged words, cutaways and audio mix.
Every session edit requires the exact version and digest from that state. Word edits also require wordsDigest.
Refresh status after an edit or a stale-state error. Never retry a stale edit with guessed values.
The Activity tab shows current agent work and the shared history provides revert/undo.

Video lanes use -1 for V2, -2 for V3 (up to -8). Graphics use 0/1 for G1/G2.
`add_cutaway` copies a local clip to a chosen lane. Video sound stays off until `video_audio` opts in.
Track Hide removes picture and sound; Mute silences source sound while preserving picture.
`text_card` adds an editable Title, Lower third, Big word, Subtitle, Quote, Stat or Name tag.
Text cards support rounded/sans/serif/mono fonts and color. Double-click one in the phone preview for a draft editor; Save is one undo step.
`frame` returns a PNG path for the edited output; `export` produces a verified local movie.

Worked example: inspect `status`, then call `add_cutaway` with file `/tmp/demo.mp4`, time 3, lane -1,
and that status's version/digest. Read status again. Call `video_audio` with the returned clip id,
enabled true, and the refreshed version/digest. Export a preview, inspect a frame, then export final.
If the clip does not help the story, use `undo` with the current version/digest.

`eday suggest --json` (or MCP `suggestions`) previews deterministic filler, pause, emphasis, B-roll and opening ideas.
Nothing is applied automatically. Only filler and pause removals support `accept_suggestion`, which requires
id, version, digest and wordsDigest from the preview; other suggestions need a creative/manual edit.
CLI equivalent: `eday suggest --accept <id> --version <n> --digest <d> --words-digest <w>`.
Always listen to the result: hesitation and pauses can carry meaning. Never accept all suggestions blindly.

Overlay `overlay_transform` sets x/y in canvas fractions, scale 0.1–4 and opacity 0–1.
`overlay_keyframes` replaces the same transform keys shown in the app. Each key has `time` in original overlay-local seconds,
`transform` with x/y/scale/opacity, and `interpolation` of smooth, linear or hold. Empty keys restore the static transform.
Clear keys before using `overlay_transform` on an animated overlay.
`overlay_fades` sets optional picture fadeIn/fadeOut in seconds (0–10; zero disables).
Imported audio tracks support independent optional `fades` through `audio_mix`; linked mic fades follow
original recording boundaries. Keep fades off unless they serve the edit. Source video sound is independent.
In the app, select overlays and use ⌘C/⌘V to paste within the same project; lane menus choose a destination.
