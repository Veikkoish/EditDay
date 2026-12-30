# EditDay: agent operating rules

Start with `docs/MODULES.md` (which module owns what) and read only the files your task touches. `docs/ARCHITECTURE.md` and `docs/DECISIONS.md` are for the area you change. Any UI change: read `docs/DESIGN.md` first (tokens, states, review loop).

## Testing
- While iterating: `swift test --filter <Module>Tests` (module from `docs/MODULES.md`). Run full `swift test` once, at the end of a medium or big change. A bug fix gets a regression test.
- E2E UI tests (`scripts/ui-test.sh`, ~2 min) are slow: never run them after small edits or while iterating. Run them once, just before a commit that touches app UI (use `-only-testing:` for the affected tests when the change is narrow, the full suite for broad ones). Unit tests are cheap: run them as often as useful.
- New E2E coverage extends the shared launch in `App/EditDayUITests/EditorTestCase.swift` (one untouched fixture project per test, opened from the library); never launch the app from a test. Tests run under their own bundle ID, so they leave the installed app and its settings alone.
- App UI: `--snapshot <view> <png> --project <dir>` renders a view to a PNG without launching the full app.

## Engineering rules
- Layout and dependency rules: `docs/ARCHITECTURE.md` §1. New top-level folders or dependencies need an ADR in `docs/DECISIONS.md`.
- Swift 6 strict concurrency; no force unwraps outside tests; typed errors; files under ~400 lines.
- Logic goes in Core or Pipeline, never in `eday` or the app; network code only in Services. Keep `docs/MODULES.md` current.
- `project.json` is a contract: add optional fields only, no `schemaVersion` bump, with an old-format round-trip test.
- Never commit `.env`, media, models, `workspace/` or the generated `.xcodeproj`. `ANTHROPIC_API_KEY` is unused (ADR 0008); OpenAI only where a feature says so; Brave/GIPHY go through `UsageLedger`. External clients degrade gracefully without a key.
- Creative defaults: authentic, calm, not sensational, no SFX by default.
- Skill edits (`integrations/claude-code/skills/editday/SKILL.md`) also need `Doctor.skillHash` updated.

## Workflow
- Commit when a complete feature is done and its tests and build pass: one conventional commit per feature, not per small edit. Never push or publish without the user asking.
- After committing a change to the app, run `./build.sh` in the main checkout: it builds, replaces `/Applications/EditDay.app` and reopens it (user, 2026-12-30). Do not leave one-off copies: no `.build-app/` folders, and delete a trial build made elsewhere for snapshots when done. Do not install while an export is running in the app.

## Build cleanup
- Old `.build-*` scratch builds and caches may be removed when disk is tight. Verify each candidate is an ignored, untracked build artifact that nothing is using. Never delete source, tracked files, `workspace/`, user media, models or secrets.
