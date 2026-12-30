# EditDay: architecture

Phase 1 turns this into code and finalizes the schema. Changes to anything marked **contract** need an entry in `DECISIONS.md`.

## 1. Repository layout (contract)

```
editday/                          ← its own git repo (ignored by the parent Content repo)
├── AGENTS.md                     agent operating rules (read first)
├── README.md                     human quick start
├── Package.swift                 SwiftPM root: libraries, CLI, tests
├── project.yml                   XcodeGen spec for EditDay.app (generated .xcodeproj is gitignored)
├── .env / .env.example           secrets (gitignored) / template
├── .gitignore
├── Sources/
│   ├── EditDayCore/              pure model + logic, no Apple media frameworks
│   │   ├── Model/                Project, Source, Cut, Caption, Cutaway, Style, Layout (Codable)
│   │   ├── Timeline/             time math, word-index ↔ time mapping, cut list ops
│   │   ├── Text/                 caption grouping, script alignment, vocabulary
│   │   ├── Persistence/          ProjectStore (load/save/migrate, atomic writes, version counter, lock, history snapshots, activity log, file watching), Config + ActiveProject
│   │   ├── Platforms/            platform display + safe-zone model (preview, renderer, eval share it)
│   │   └── Resources/platforms/  tiktok.json · instagram.json · shorts.json
│   ├── EditDayMedia/             AVFoundation: probe, audio extract, composition builder, compositor, export
│   ├── EditDaySpeech/            SpeechEngine protocol + AppleSpeechEngine, WhisperCppEngine, OpenAIWhisperEngine
│   ├── EditDayVision/            OCR, faces, saliency/crop path, segmentation, scene/motion analysis, phash
│   ├── EditDayGraphics/          caption + still rasterizers, SF Symbol/emoji rendering, MotionRenderer (WKWebView → alpha video)
│   │   └── Resources/            styles/default.json · motion/templates/*.html (+ *.params.schema.json)
│   ├── EditDayServices/          external clients + seams: Brave, Wikipedia, Openverse, GIPHY, OpenAI,
│   │                             publishers (YouTube, Instagram, TikTok, UploadPost), MediaStore, TranscodeService, Secrets, UsageLedger
│   │   └── Resources/            pricing.json
│   ├── EditDayPipeline/          use-case orchestration: Ingest, Transcribe, ScriptMatch, Analyze, Roughcut, Cutaways, Render, Publish (jobs)
│   │   └── Resources/            project-CLAUDE.md template
│   ├── EditDayEval/              metrics + report writer
│   ├── EditDayInboxKit/          messages, address rules and sending for the home server; Foundation only, macOS and iOS
│   └── eday/                     CLI (swift-argument-parser): parse args → call Pipeline → print summary
├── App/
│   ├── EditDay/                  SwiftUI app: Views/, ViewModels/, Resources/ (thin; logic lives in the kit)
│   ├── EditDayPhone/             iPhone app that sends media to the home server (ADR 0037)
│   └── EditDayPhoneShare/        its share extension
├── server/                       home server that takes media from the phone: Python, standard library only (ADR 0037)
├── Schemas/
│   └── project.schema.json       JSON Schema of project.json (generated from or checked against the models in tests)
├── Tests/
│   ├── EditDayCoreTests/ …       one test target per module; fixtures in Tests/Fixtures (small, committed)
├── integrations/
│   └── claude-code/skills/editday/SKILL.md   global Claude Code skill (installed to ~/.claude/skills)
├── scripts/                      bootstrap.sh, gen-xcodeproj.sh, lint.sh, install-claude-skill.sh
├── docs/                         ARCHITECTURE, DECISIONS, MODULES, DESIGN, editor-controls, research/
├── refs/                         reference data for evals (media is gitignored)
├── workspace/                    dev projects (gitignored); the real projects dir comes from config
└── .agent/                       agent coordination: heartbeat, lock (gitignored)
```

### Module dependency rules (contract)
```
EditDayCore  ←  EditDayMedia, EditDaySpeech, EditDayVision, EditDayGraphics, EditDayServices
             ←  EditDayEval (Core)
             ←  EditDayPipeline (depends on all of the above, incl. Eval)
eday, EditDay.app  →  EditDayPipeline (+ Core models). No business logic in eday or the app.
```
- `EditDayCore` imports Foundation only, so it is fast to test.
- SwiftPM bundles resources only from inside a target's own directory, so resources live in `Sources/<Target>/Resources/` and are accessed via `Bundle.module` in that target.
- Network code lives only in `EditDayServices`, and in `EditDayInboxKit`, which the iPhone app shares. Media frameworks only in Media/Vision/Graphics/Speech.
- Every external dependency sits behind a protocol, with a fake for tests.

## 2. Tooling
- Swift 6 (strict concurrency), macOS 26 deployment target, Apple Silicon.
- SwiftPM deps (keep minimal): `swift-argument-parser`. Prefer Apple frameworks over packages; any new dependency needs an ADR.
- External binaries (installed by `scripts/bootstrap.sh`, checked by `eday doctor`): `ffmpeg`, `whisper-cpp` (+ model in `~/.editday/models/`), `xcodegen`. Optional, installed by the user: Blender 5+ (ADR 0031).
- Formatting: `swift-format` (Xcode toolchain) with `.swift-format`. `scripts/lint.sh` checks the lines changed since main, `lint.sh all` everything; neither reports layout, because the code is more compact than the tool's one style. Do not reformat existing files.
- Build/test: `swift build`, `swift test`, `xcodegen && xcodebuild -scheme EditDay build`.

## 3. Runtime layout (user data)
```
~/.editday/
├── config.json                 projectsDir (default ~/Movies/EditDay-Projects), scriptsDir (default ~/Documents/EditDay/Scripts), footageDirs, budgets
├── active.json                 the project open in the app (eday defaults to it)
├── usage.jsonl                 metered API calls ledger (service, units, est. cost, project)
├── vocab.txt                   global vocabulary, grows from corrections
├── models/                     whisper models
└── cache/                      shared asset cache (by content hash)

<projectsDir>/<project>/
├── project.json                THE timeline (contract)
├── script.md                   optional
├── vocab.txt                   optional project terms
├── media/                      links/copies of sources (+ proxies/)
├── derived/                    words.json, captions.json, analysis.json, activity.jsonl, jobs.json, logs/ (regenerable except activity)
├── .history/                   NNNN-<command>.json snapshots (undo stack for Claude + manual edits)
├── assets/                     fetched/rendered assets + source.json licenses; motion/*.mov
├── renders/                    outputs
├── eval/                       reports
└── CLAUDE.md                   short per-project hint: which eday commands to use

<projectsDir>/Archived Projects/<project>.zip   archived projects (ADR 0064)
```
Rule: everything in `derived/` and `assets/` can be regenerated from `project.json` + sources. `project.json` holds only **decisions**.

## 4. `project.json` v1 (draft; finalized in Phase 1)
```jsonc
{
  "schemaVersion": 1,
  "id": "sim-card", "title": "How SIM cards prove you hold a key",
  "version": 42,                                   // increments on every write (conflict detection)
  "layout": "ab-roll",                             // ab-roll (default) | cutout; enum may grow (split, pip…)
  "format": { "width": 1080, "height": 1920, "fps": 30 },
  "style": "default",                              // Resources/styles/<name>.json, overridable inline
  "sources": [
    { "id": "a", "mediaId": "sha256:…", "path": "media/raw.mp4", "role": "talent",
      "rotation": -90, "duration": 115.2 }
  ],
  "transcript": { "engine": "apple", "file": "derived/words.json", "corrections": [ { "word": 213, "text": "Ki" } ] },
  "cuts": [ { "id": "c1", "source": "a", "in": 0.42, "out": 6.10, "crop": { "mode": "auto-face", "follow": true } } ],
  "captions": { "mode": "auto", "overrides": [ { "card": 17, "text": "Ki can't be" } ] },
  "cutaways": [
    { "id": "k1", "start": { "word": 40 }, "end": { "word": 52 }, "placement": "full",
      "kind": "photo", "asset": "assets/photo/st-chip.png", "motion": "slow-push" },
    { "id": "k7", "start": { "word": 120 }, "end": { "word": 140 }, "placement": "full",
      "kind": "motion", "params": { "template": "challenge-response", "values": { "challenge": "259023…" } } }
  ],
  "background": null,                              // layout cutout: { "kind": "image|video|motion", … }
  "music": null,
  "publish": { "yt": { "title": "…" }, "ig": {}, "tt": {} }
}
```
`publish` in `project.json` is unused: the publish record (drafts, upload state, video id) is the sidecar `publish.json` in the project folder (ADR 0022).
Key properties:
- **Times anchored to words** (`{ "word": n }`) where possible, so recutting doesn't break cutaways or captions. Raw seconds are allowed as `{ "t": 12.3 }`.
- Cut `in`/`out` are in **source time**; output time is derived.
- Unknown fields are preserved on load/save (forward compatibility); migrations are keyed by `schemaVersion`.
- Writes are atomic (temp + rename). Every mutating `eday` command takes `.lock`, bumps `version`, writes a `.history` snapshot and an `activity.jsonl` entry. The app does the same for manual edits, reloads on external change, and refuses to save over a newer `version` (it rebases or asks).

## 5. Rendering pipeline
`CompositionBuilder` (project → `AVMutableComposition` + `AVMutableVideoComposition` with custom instructions) → `EditDayCompositor: AVVideoCompositing` (Core Image graph per frame: source transform/crop/zoom → layout placement → segmentation mask (C) → cutaways (footage, stills, motion alpha video), captions) → `AVPlayer` (app preview) or `AVAssetWriter` / export session (hardware HEVC/H.264, AAC). Preview and export share 100 % of this path. Rasterized overlays are cached by content hash.

## 6. Speech
`protocol SpeechEngine { func transcribe(audio: URL, hints: Vocabulary) async throws -> WordTranscript }`, where `WordTranscript` = `[Word(text, start, end, confidence)]`. All engines map to it. Correction and grouping are pure functions in Core, with unit tests on fixtures (including the "Kai → Ki" case).

## 7. Jobs
Long operations are `Job`s (id, kind, status, progress, log path) persisted in `derived/jobs.json`. The CLI runs them inline; the app shows progress. This is also the seam for running jobs on the future home server (VidConvert).

## 8. Errors and logging
Typed errors per module; `eday` maps them to one-line messages + exit codes. `os.Logger` with subsystem `com.fridaybuilds.editday`; verbose logs go to `derived/logs/`, never to stdout by default (protects the token budget).
