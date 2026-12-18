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

## 0005 Motion graphics = deterministic HTML/SVG rendered to alpha video (2026-12-16, accepted 2026-12-17; detailed by ADR 0017)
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
**Amended 2026-12-17 (user request):** the caption box is now symmetric around x = 0.5 (the tighter side sets the width), the default size is 0.040, and the TikTok action column moved to screen x 0.855–0.985 to match the real app.

## 0017 MotionRenderer backend: WebKit, premultiplied HEVC alpha, the video-cutaway path (2026-12-17, accepted)
**Context:** ADR 0005 needed a spike. The Phase 6 Task A gates all pass (`experiments/06-motion/spike/verdict.md`). Measured on a debug build: 54–85 fps at 1080×1920; frames are exact and deterministic; decode runs at ≥ 495 fps; 43–55 KB/s for static pages.
**Decision:**
- **Backend `webkit-1`** (`WebKitMotionRenderer`, `MotionRenderers.default()`).
  - An offscreen WKWebView sits in a borderless window that is never ordered front, with activation policy `.prohibited`.
  - The view is W/scale points with `pageZoom = 1/scale`, so snapshots are exactly W×H. `takeSnapshot` runs with `afterScreenUpdates = false`.
  - All WebKit work runs on the main actor. There is no run-loop pump: Swift's async main runs the main CFRunLoop in `fb`, and so does the test host.
- **Transparency** uses the non-public KVC `drawsBackground = false`. The public API alone renders opaque white.
  - It is guarded by a selector check (`setDrawsBackground:` / `_setDrawsBackground:`); a missing selector throws `.unavailable`.
  - Two canary tests fail loudly: `drawsBackgroundSelectorStillExists` and `drawsBackgroundKVCKeepsThePageTransparent`.
  - Fallback order if WebKit breaks it: dual-background capture (`--method dual`), then Core Animation templates.
- **Virtual clock** (`VirtualClockScript`). `performance.now`, `Date`, rAF and timers follow the host.
  - Per frame: set t, fire timers, flush rAF, await `ed.render(t)`, seek `document.getAnimations()`, force layout, snapshot.
  - The page contract is `Resources/motion/templates/README.md` (`edHost`, `ed`).
- **Writer** (`AlphaVideoWriter`): `.hevcWithAlpha` with `kVTAlphaChannelMode_PremultipliedAlpha` and quality 0.9.
  - At quality 0.75, HEVC ringing fringes text edges.
  - It tags 709 and writes no audio. Input is premultiplied sRGB BGRA. It never falls back to straight alpha.
- **Isolation and liveness**
  - Pages load from a file URL with read access to their own folder only.
  - A content rule list blocks http(s), ws(s) and ftp. Non-file navigations are cancelled. The website data store is non-persistent.
  - Each frame has a 10 s deadline and loading has 20 s (`MainActorDeadline`). On a timeout the WebContent process is SIGKILLed. A crash fails fast.
  - Output goes to a hidden `.partial-*.mov` and is moved into place only on success. Failure, timeout and cancellation all leave no file, and the previous file stays.
- **Compositing:** `kind: motion` takes the video-cutaway branch, with `assetIn` ignored.
  - `CutawayLayer.Source.video` carries `alpha` (`.none` / `.premultiplied` / `.straight`), read from the track's format description.
  - Only `.straight` is converted (`premultiplyingAlpha()`). CoreImage already treats BGRA as premultiplied, so source-over is correct. Gates c1–c3 pass at 1080×1920 and 540×960, and `MotionAlphaCompositingTests` guards this.
  - A hand-added alpha `.mov` keeps its alpha as `kind: video`.
- **Pipeline (B, per the phase plan):**
  - The hash is `sha256(backend ‖ canonical spec JSON ‖ page bytes)`.
  - Each piece is cached as `assets/motion/<hash>.mov` plus a sidecar, and gc'ed after 20 history versions or above 1 GB.
  - A piece is rendered to its slot's duration and re-rendered by `fb render` when its hash changes.
- **New folders:** `Sources/EditDayGraphics/Motion/`, `Sources/EditDayGraphics/Resources/motion/`, `Sources/EditDayPipeline/Motion/` and `Tests/EditDayGraphicsTests/Fixtures/`. No new top-level folder. The Graphics target and its tests gain resources.
- **New Apple frameworks:** WebKit and Network (Network in tests only). No new package dependency.
**Consequences:**
- One WebContent process runs per render, with a ~45 MB footprint; the GPU process is not measured.
- The KVC can break with a WebKit update. The canaries catch it, and the fallback is above.
- Bytes/s is measured on static pages only; animated templates must be re-measured (Task C).

## 0018 Timeline edits: caption boundaries, crop, manual word text, strict edits, motion prepare (2026-12-17, accepted)
**Context:** Phase 6b adds a timeline editor, inline word-text edits and an inspector to the app. Every edit must be one shared-history version visible to `fb`. Derived files must not drift from `project.json` across undo, `fb history --revert`, hand edits or a crash.
**Decision:**
- **`captions.boundaries`** (additive `project.json` field): `[{op: "split"|"merge", at: <source s>}]`, applied to the grouped cards before overrides (tolerance 0.05 s). Non-matching boundaries are orphaned and kept. They are never baked into `derived/captions.json`, so undo reverts them.
- **`params.crop`** `{x, y, w, h}`: normalized to the upright asset frame, top-left origin, for photo and video only (`motion` ignores it). `RenderTimeline.Cutaway.crop` carries it.
  - A crop outside [0, 1] or with a side under 0.05 is ignored with a render note.
  - It is applied before cover-fit, with slow push after: the layer provider crops stills, and the compositor crops video. Preview, stills and export share the path.
- **Manual word text:** `project.json` `transcript.corrections` is the truth, and `derived/words.json` follows it.
  - The marker `derived/words.manual.json` lists the corrections baked into `words.json`: `[{word, start, original, text}]`. `writeWords` (transcribe/script) writes it under the project lock. A missing marker (legacy) means "all current corrections are applied".
  - `ManualTextSync.reconcile` diffs the marker against the corrections (`ManualCorrections.reconcile`) under the project lock.
    - It reverts or sets `.text` only; timings never change. Equal → no write.
    - `words.json` is written first, then the marker, then `captions.json`. A fresh `captions.json` is rewritten unchanged; an absent or stale one is frozen to the pre-edit (pre-boundary) grouping. A text edit never moves a card.
    - It runs after `ProjectSession.setWordText` (command `word-text`), in the session's refresh when the corrections changed (and once on open), and after `HistoryService` undo/redo/revert. It is idempotent, so a crash heals on the next run.
- **Strict edits:** `ProjectSession.edit(command:expected: EditBase)` refreshes, then requires the same version **and** digest, else `staleEdit`. A conflicting save is `staleEdit` too. No rebase. The older transcript/caption edits keep their rebase-once behavior.
- **Motion prepare / hash-resolved preview:** `MotionPipeline.prepare(projectDir:id:)` renders `assets/motion/<hash>.mov` + sidecar and never mutates `project.json`. `RenderInputs` points a motion cutaway at the file for its current hash when it exists, else at the recorded `asset`. The hash uses `MotionRenderers.defaultBackend` without instantiating WebKit. `fb render` records `asset` + `hash` as before.
- **Activation policy:** `WebFrameCapture` sets `.prohibited` only when the host is not `.regular`, so inside EditDay.app the app keeps its Dock icon and menu bar.
- **New public API in Core:** `ProjectStore.acquireExclusive()` (the project `.lock` for derived-file writers; not reentrant).
**Consequences:**
- A frozen `captions.json` stops regrouping when the text changes. `fb captions` regenerates it.
- A prepared but unrecorded motion file can be deleted by `gc` after the 600 s grace period. The next `fb render` re-renders it; no data is lost.
- A motion cutaway without a recorded `asset` is not previewed (it is dropped before hash resolution).

## 0019 Layout C cutout: precomputed person matte, red-mask blend, determinism (2026-12-17, accepted)
**Context:** Phase 7 spike (`experiments/07-cutout/spike/verdict.md`). `VNGeneratePersonSegmentationRequest` at `balanced`/`accurate` gives byte-equal masks regardless of frame order, request reuse or jump cuts; `fast` is really stateful. Accurate costs 44 ms/frame on the M4; the compositor only sees composition time on one serial queue.
**Decision:**
- **Mask source:** a precomputed matte per source, never Vision in the compositor. `PersonMatte` (EditDayVision, `BlockingIO`) writes `assets/matte/<mediaId sha256 prefix 16>-accurate.mov`: HEVC gray-in-luma, ~4 Mbit/s, Rec.709 tags, in the **source's geometry** (coded size, `preferredTransform`, the source's own PTS). Vision runs with the orientation derived from `preferredTransform`; its 3:4 mask is stretched per axis to the upright frame, then mapped back with the inverse of the compositor's upright step. `MatteCache.ensure` makes missing mattes in `fb render`; preview and stills use existing files only, else plain A.
- **Composition:** one muted matte track per source inserted with A's exact segment ranges; the background is a still (`LayerProvider.background`, cached per canvas) or a muted video track inserted back to back over [0, total). Both are in `requiredSourceTrackIDs` only when `EditDayInstruction.cutout` is set. Non-cutout projects: `cutout == nil`, no extra tracks, no extra instruction fields.
- **Blend convention:** pass-through context unchanged. The matte goes through the identical `fill` as A, its red channel is stretched [4/255, 251/255] → [0, 1] and clamped (absorbs video-range rounding), then `CIBlendWithRedMask(person, background, mask)`. Order: black → background → masked A → cutaway → caption. No feather, no spill suppression.
- **Determinism:** every consumer decodes the same matte file, so export, stills and preview get identical masks (tested: sequential, random and reversed still access). A matte whose geometry differs from its source is refused with a note.
**Consequences:** the first `fb render` of a cutout project pays ~2.5 min per 2 min of source (SIM: 152 s, 21 MB). A different OS version may produce a different matte; the cache keeps a project stable. Thin warm hair fringe on dark backgrounds is accepted for v1.

## 0020 Project discovery and composition sections (2026-12-17, accepted)

- Active project saves merge both previous and new locations into a per-home history under a lock. Scan the configured library too. Standardized paths distinguish project copies. Unreachable remembered folders stay visible.
- The app offers a local Whisper first pass and an optional first rough cut. Recheck the starting project inside the write lock. Existing editorial work takes precedence. Render mastering stays at the style target and preview gain remains bounded by AVAudioMix.
- Optional `compositionSections` on v1 projects override inherited layout on half-open ranges of edited output milliseconds. Remap surviving footage after cuts. Video places the whole source. Cutout masks it before placement, with graphics above or below. Hidden draws the selected color and graphics. All preserve audio and captions. Live editing and final render share the source matte cache. Reading a still never starts Vision.

## 0021 Frame edits alongside transcript editing (2026-12-17, accepted)

- Use absolute output frame indices at the editing boundary, at project fps. Keep existing source seconds in cuts, preserving untouched legacy times. Left halves retain their IDs. An adjacent split leaves video and audio continuous. Picture deletion ripples downstream material. Refuse deletion of the last picture because an empty cut list already means use the original footage.
- Manual timing takes precedence over word anchors. Optional v1 cutaway fields are `manualRange`, `lane`, `mediaOffset` and `motionRange`. Keep original motion timing for cache resolution and advance the media offset when slicing. G2 composites over G1. Video and motion with manual ranges loop if extended. A section can put both behind the person. Captions always draw last.
- `captions.manual` holds independently timed and editable cards. `captions.suppressed` records source-card keys replaced by a manual edit. One-frame manual edits bypass the duration heuristics used for automatic generation. Words and captions remain separate editing surfaces.
- One session transaction per completed gesture or command, guarded by project version and digest. Snapping is optional and off by default. Audio stays linked to picture. A waveform, whole-output overview, frame ruler and frame entry support precise adjustment even without a transcript.

## 0022 YouTube publishing: sidecar record, token file, scopes, exit code 4 (2026-12-17, accepted)
**Context:** Phase 8a uploads the current final render from `fb` and the app. A record in `project.json` would be erased by undo, would bump `version` (making the render look stale) and would flood `.history`.

**Decision:**
- The record (drafts, upload state, video id) is `<project>/publish.json`, written atomically (0600) under a non-blocking `flock` on `publish.lock`. `Project.publish` stays unused.
- Resumable session URIs are capabilities: they live only in `$EDITDAY_HOME/secrets/youtube-sessions/<projectId>.json` (0600). An existing session is queried before any new upload starts.
- The OAuth token is `$EDITDAY_HOME/secrets/youtube-token.json` (0600), shared by `fb` and the app. Not the Keychain: ACLs prompt or fail across unsigned rebuilds and between two binaries.
- Scopes are `youtube.upload` + `youtube.readonly` (the latter for the channel title). Narrow only after a live test.
- `fb` exit code 4 means a remote or network failure during publishing, safe to retry. 1 stays setup/auth/validation, 2 stays in flight or already published.

## 0023 Instagram Reels and TikTok inbox publishing: per-provider sidecars, fixed Meta port, duplicate guard (2026-12-17, accepted)
**Context:** Phase 8b+8c adds two platforms next to 0022. Instagram's `media_publish` is irreversible and public, TikTok refresh tokens rotate, and an older build of the app may run against the same projects.

**Decision:**
- Drafts and attempt state are `<project>/publish.instagram.json` and `<project>/publish.tiktok.json` (0600, atomic, under the existing `publish.lock`), not new keys in `publish.json`: an older app's synthesized Codable would drop unknown keys on save and erase a `done` record. Attempt state is never kept in `secrets/`, because disconnect deletes the session files there. Capability URLs are only in `secrets/instagram-sessions/` and `secrets/tiktok-sessions/`.
- App keys come from `Secrets`, else `$EDITDAY_HOME/secrets/publish.env`.
- Meta redirects to exactly `http://localhost:8723/callback/` (Meta wants an exact registered URI). The listener binds 127.0.0.1:8723 only. TikTok uses an ephemeral port (its registration allows a port wildcard) and a hex SHA-256 PKCE challenge.
- Instagram duplicate guard: `publishAttempted` is durable before `media_publish` is sent. Any answer that does not prove nothing was posted leaves `unknownOutcome`, and `media_publish` is not called again unless the user passes `--retry-publish` (app: its own confirmation). A `PUBLISHED` container settles as done. Posting needs `--confirm-account <username>` (app: a dialog naming the account).
- TikTok is inbox-only: the video arrives as a draft, the caption is copied for pasting. Token refresh holds a blocking `flock` on `secrets/tiktok-token.lock` and re-reads the token after acquiring it, since `fb` and the app share a rotating refresh token.

**Consequences:** an unknown outcome needs a human look at Instagram. Meta's POST code exchange, the loopback URI in dev mode and user-vs-Page token on rupload are unverified until the live test.

## 0024 Music catalog: Openverse only, permissive licenses, explicit downloads (2026-12-17, accepted)
**Context:** The backlog asks for a searchable music browser across YouTube, Instagram and TikTok. Findings (2026-12-17):
- **YouTube Audio Library:** no public API. Only unofficial scrapers, which we won't use. Browse it in YouTube Studio.
- **Instagram:** the Audio API (`/ig_audio`) works only with Facebook Login, has no preview and no start point (`docs/research/platform-apis.md`). It is for attaching a sound at publish, not for rendering one into the video.
- **TikTok:** the Commercial Music Library sits under the Business API, which needs separate app access and a business account token. Its tracks are cleared for TikTok only. Whether an unvetted app can get access is unconfirmed.
- **Openverse audio** (`api.openverse.org/v1/audio`): no key, returns license, creator, duration and a direct URL (Jamendo, Freesound, Wikimedia). Checked live.

**Decision:**
- The only searchable catalog is Openverse. YouTube/Instagram/TikTok tabs stay manual: link out, record the sound title for a manual finishing step.
- Only CC0, public domain and CC BY are shown. By-SA, NC and ND are dropped: a music bed in a monetised video is an adaptation. Allowed tracks are marked licensed for all three platforms.
- CC BY tracks carry a credit line ("Music: "title" by artist (CC BY 4.0) url") stored as the track attribution, which already flows into publish descriptions.
- Search returns metadata only; preview streams. A file is downloaded only when the user adds the track (≤25 MB) into `$EDITDAY_HOME/cache/music/`. The browser shows the cache size and a Clear button. Project audio is a copy, so clearing never breaks a project.
- Freesound's own API (needs OAuth for full downloads) and Pixabay (no music endpoint) are not used.

**Consequences:** Catalog quality is Jamendo/Freesound level, not a commercial library. A native platform sound (Instagram/TikTok trending audio) can't be rendered into the export, only noted for manual attach.
