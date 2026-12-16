---
name: editday
description: Edit Fridaybuilds talking-head videos with the EditDay `fb` CLI. Use when the user says "edit my video", "edit my new video", "new EditDay project", "cut the retakes", "add captions", "add cutaways", "fix the transcript", "render it", "undo that edit", or otherwise asks to work on an EditDay project.
---
# EditDay

EditDay turns raw talking-head footage into a captioned 9:16 video. You edit through the `fb` CLI; the user
watches the same project live in EditDay.app. Never edit `project.json`, `derived/` or `.history/` by hand.

If `fb` is not on PATH, build it in the EditDay repo (`swift build`) and use `.build/debug/fb`.

## Which project
Commands use the active project (set by the app, `fb new` or `fb open`). Pass `--project <dir>` only to override.
If `fb` says there is no active project, ask which video, then `fb open <name>` or `fb new <name>`.

## Default flow
1. `fb status` first, always. It says what exists and what is stale. Skip steps that are already done.
2. New footage: `fb new <name>` if needed, then `fb ingest <files…>`.
3. `fb transcribe`: transcribes and auto-links a matching script. If the user names a script: `fb script set <file>`.
4. `fb roughcut --dry-run`, check the plan against `fb transcript`, then `fb roughcut`.
5. `fb captions`: groups the words into 1–3 word cards.
6. `fb render --preview` for a fast look, `fb render` for the final file.
7. `fb eval --ref <dir>` only when a reference folder exists (loudness, cuts, captions, safe zones).
8. Report briefly: what changed, new duration, output path, warnings. The user reviews in the app.

## Commands
| Command | What it does |
|---|---|
| `fb status` | Compact project overview. Read this first. |
| `fb new <name> [--title T] [--layout ab-roll\|cutout] [--script F] [--projects-dir D]` | Create a project and make it active. |
| `fb open [<name or path>] [--no-launch]` | Make a project active and open the app. |
| `fb ingest <files…> [--copy]` | Add media as sources (symlinked unless `--copy`). |
| `fb transcribe [--engine apple\|whisper\|openai] [--source ID]` | Words with timestamps. `openai` costs money: ask first. |
| `fb script match` | Find and link the script that matches the transcript. |
| `fb script set <file>` | Copy a script into the project and link it. |
| `fb transcript [--from N] [--to M]` | Sentences with word indices; use a range on long videos. |
| `fb roughcut [--dry-run]` | Cut silences, head/tail and retakes. |
| `fb captions [--lowercase]` | Regroup the transcript into caption cards. |
| `fb render [--preview] [--out F]` | Export to `renders/`; `--preview` is 540×960 and fast. |
| `fb sheet <from> <to> [--render F]` | 4×4 contact sheet of a render between two times (seconds). |
| `fb eval --ref <dir>` | Score against a reference folder, incl. caption safe zones for TikTok/Reels/Shorts. |
| `fb history [--limit 20]` | List versions with command, summary and time. `--limit` is capped at 27. |
| `fb history --revert <N>` | Restore version N as a new version. |
| `fb usage [--month YYYY-MM]` | Metered API usage and cost. |
| `fb doctor` | Check tools, keys, disk and this skill's install state. |

Every command takes `--json` and `--project <dir>`. `fb <command> --help` is the source of truth.

Not available yet: cutaways (Phase 5), motion graphics and publishing (later). If asked for them, say so; don't
improvise with ffmpeg or hand-edited JSON.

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
- Read the transcript with `fb transcript`, in ranges (`--from/--to`) once you know where to look.
- `fb sheet` costs image tokens: only for a visual question (framing, caption placement), over a narrow time range.
- Don't watch or decode video files, and don't re-run transcribe or a final render just to look at something.

## Safety
- Every project mutation is logged and reversible: `fb history`, then `fb history --revert <N>`. A revert is itself a new version.
- "Undo that" = revert to the version before the step in `fb history`. Tell the user which version you restored.
- The user may be editing in the app at the same time. If `fb` reports a version conflict, re-run `fb status` and
  re-plan from the new state; don't force the old edit over theirs.
- Never delete source media or renders unless the user asks.
