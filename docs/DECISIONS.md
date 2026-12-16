# Decisions (lightweight ADR log)

Format: `## NNNN Title (date, status)`, then context, decision, consequences in a few lines. Append only; supersede rather than edit.

## 0001 Native Swift, no Python/Node (2026-12-16, accepted)
**Context:** a native Mac app was requested; disk is tight; preview and export must match.
**Decision:** Swift 6 for everything (SwiftPM kit + `fb` CLI + SwiftUI app). External binaries only for ffmpeg and whisper.cpp.
**Consequences:** no PyTorch/WhisperX; forced alignment comes from engine word timings + script correction. Motion graphics are rendered with WebKit, not Node/Remotion.

## 0002 One compositor for preview and export (2026-12-16, accepted)
**Decision:** a custom `AVVideoCompositing` on Core Image/Metal drives both AVPlayer preview and export.
**Consequences:** WYSIWYG; segmentation masks and overlays live in one place; the compositor is the highest-risk code, so it is Opus-owned.

## 0003 project.json holds decisions only (2026-12-16, accepted)
**Decision:** derived data (words, analysis, assets, renders) is regenerable and lives outside `project.json`. Times are anchored to word indexes where possible.

## 0004 CLI over MCP for Claude (2026-12-16, accepted)
**Decision:** Claude uses `fb` via Bash, guided by `CLAUDE.md`. MCP tool schemas would cost context every turn. A thin MCP wrapper can come later if useful.

## 0005 Motion graphics = deterministic HTML/SVG rendered to alpha video (2026-12-16, proposed; Phase 5 spike decides)
**Decision:** motion pieces are self-contained HTML following the `window.ed.render(t)` contract, rendered offscreen by WKWebView into HEVC-with-alpha. Templates first, bespoke only when needed.
**Fallback:** Core Animation templates in Swift if the spike fails (speed or frame exactness).

## 0006 XcodeGen for the app project (2026-12-16, accepted)
**Decision:** `project.yml` is the source of truth; the `.xcodeproj` is generated and gitignored. Avoids pbxproj churn and makes the project agent-editable.

## 0007 Storage/transcode behind protocols for VidConvert (2026-12-16, accepted)
**Decision:** `MediaStore` and `TranscodeService` protocols; local implementations now, VidConvert (home server) later. Sources are identified by content hash.

## 0008 Claude Code is the runtime brain; no Anthropic API (2026-12-16, accepted)
**Context:** the user operates EditDay through Claude Code and doesn't want API spend.
**Decision:** no LLM API calls from the app or `fb`. Creative decisions happen in the user's Claude Code session via `fb`, guided by a global `editday` skill. An optional app button may run `claude -p` headless. The app is the live view: active project, file watching, activity feed, history-based undo.
**Consequences:** `fb` output must be compact and self-explanatory; every mutation is logged and reversible.

## 0009 v1 output scope: A/B roll + floating cutout (2026-12-16, accepted; supersedes the split-section default)
**Decision:** v1 renders only `ab-roll` (talking head ↔ full-frame cutaways: footage, stills, motion graphics) and `cutout` (segmented talent over a background). Split sections, PiP, headroom overlays and build montages are deferred; the placement/layout enums must allow adding them later.

## 0010 Metered API usage ledger (2026-12-16, accepted)
**Decision:** every metered external call goes through `UsageLedger` (`~/.editday/usage.jsonl`) with estimated cost from `pricing.json`; optional budget caps; shown in the app and via `fb usage`.

## 0011 Phase 1 contract details (2026-12-16, accepted)
**Decision:**
- `rotation` uses the ffprobe display-matrix convention (SIM raw = −90).
- Every model type keeps unknown JSON keys in `extras`, and encoding is canonical (sorted keys, pretty).
- ProjectStore locks with `flock` on a persistent `.lock` plus an in-process registry, so there's no stale-lock takeover.
- Commit order: history snapshot, then atomic + fsynced `project.json`, then activity (best-effort).
- History files are never overwritten.
- The dev/test runtime home comes from `EDITDAY_HOME`.
- Schema validation runs outside the package (`uvx check-jsonschema`), so no Swift validator dependency.
**Consequences:** the app (Phase 4) must use the same ProjectStore. The async/digest API is tracked as known debt.

## 0012 OpenAI engine lives in EditDayServices; SpeechEngine protocol in Core (2026-12-16, accepted; amends ARCHITECTURE §1)
**Context:** ARCHITECTURE listed `OpenAIWhisperEngine` under EditDaySpeech, but network code may only live in EditDayServices.
**Decision:**
- `SpeechEngine`, `Word`, `WordTranscript`, `Vocabulary` and `SpeechError` are in Core.
- The Apple and whisper.cpp engines are in EditDaySpeech; the OpenAI engine is in Services and records usage before parsing.
- Pipeline also depends on EditDayEval (for `fb eval`); Eval depends on Core only.
- `project.json` gains an optional `script {path, origin, score}`. Transcript corrections gain optional `original`/`start`, are re-anchored by time across engines, and are never deleted (orphans are reported).

## 0013 Default speech engine: whisper.cpp large-v3-turbo + DTW (2026-12-16, accepted)
**Context:** Phase 2 bake-off (`docs/research/speech-bakeoff.md`). Corrected WER: Apple 1.6 %, OpenAI 1.6 %, whisper 2.8 %. Word timing: whisper DTW is clearly best (4.4 % of word time in silence vs Apple 13 %).
**Decision:**
- `config.speechEngine` defaults to `whisper`, and script correction always runs when a script is linked.
- Apple is available for fast drafts.
- OpenAI `whisper-1` runs only on explicit request (paid, ledger + budget).
**Consequences:**
- Transcribing a take takes ~12 s per 2 min of audio on an M4.
- The model (1.6 GB) lives in `~/.editday/models/`, and `fb doctor` warns if it is missing.

## 0014 Token budget: Sonnet orchestrator, one phase per session (2026-12-16, accepted)
**Context:** Phases 1–3 ran in one Opus main session with Opus for most implementation, reviews and fixes; about 90 % of usage was Opus.
**Decision:**
- The main session is Sonnet and runs one phase per session, ending with a hand-off.
- Opus subagents only for phase plans/contracts, high-risk code (compositor/exporter, AV/concurrency, speech engines, the motion spike), the scoped end-of-phase review, and high-severity concurrency/AV/data-safety fixes.
- Sonnet does all other implementation, fix rounds and first-pass reviews.
- 3–4 subagents per phase.
**Consequences:** expected roughly 40–50 % fewer tokens overall, with Opus down to about a quarter to a third. The Opus review remains the quality gate.

## 0015 App/CLI shared history and safe-zone semantics (2026-12-16, accepted)
**Context:** Phase 4 lets the app, `fb` and hand edits write the same `project.json`.
**Decision:**
- Undo, redo and revert are new versions built from `.history` snapshots, shared by the app and `fb history`.
- A hand edit that kept the version number is recorded as its own `external-edit` version before the next `fb` mutation, undo or revert.
- App edits carry the transcript digest / caption card they were made against and are refused if that changed.
- Caption overrides anchor on the card's source-time `start` and `end`; an override whose card was regrouped is orphaned, not moved.
- Safe zones are estimated organic margins (`docs/research/platform-safe-zones.md`). A caption also fails if it intersects a platform's right action column. Zones are never loosened to make the eval pass.
**Consequences:** a mutation may advance the version by 2. Default caption placement currently fails the action-column check; fixing placement is open work (STATUS).

## 0016 Layer placement, caption safe box and cutaway assets (2026-12-16, accepted)
**Context:** Phase 5 adds full-frame cutaways under the captions. Centered captions at centerY 0.70 crossed the platforms' right action columns (ADR 0015), and placement was split between the rasterizer and the compositor.
**Decision:**
- Placement is one explicit contract: `LayerPlacement {box, fit}` in CANVAS space. Pipeline computes it; rasterizer, render, preview, stills and `fb eval` all take it from `RenderInputs`.
- The caption box is computed from the platform JSON (`SafeArea.captionPlacement`): the intersection of all safe zones, clipped by the right action columns that overlap the caption's y-band, inset by 0.01 (1 px at 1080 is 0.00093, more than the eval's 0.0005 tolerance). Today: x 0.070–0.761, y 0.135–0.740. Cards are centered in the box (center x ≈ 0.42) and shrink to fit. Zones are unchanged. Symmetric centering (width ≤ 0.54) was rejected as the default and stays a user option.
- Every asset has a provenance sidecar `<asset>.source.json` (`AssetSource`: service, url, pageURL, license, attribution, query, fetched); inbox files use `service: "local"`.
- `kind: motion` / `text` and non-`full` placements stay in project.json and are skipped in the render timeline with a note (`TimelineBuilder.Detailed.droppedCutaways`).
- New folders: `Sources/EditDayServices/Search/` (network clients), `Sources/EditDayPipeline/Cutaways/` (use cases + footage index) and `~/.editday/cache/footage/` (index cache). No new dependency.
**Consequences:** captions sit left of center on every export, including projects without cutaways. The look needs the user's approval.
