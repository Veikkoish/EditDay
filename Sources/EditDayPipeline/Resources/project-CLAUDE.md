# EditDay project: {{title}}

Edit this video with `fb`, never by editing files directly. Start with `fb status`. The full workflow is in the global `editday` skill.

- Flow: `fb transcribe` (auto-links a matching script) → `fb roughcut --dry-run` → `fb roughcut` → `fb captions` → `fb render --preview` → `fb render`.
- Read the words with `fb transcript [--from N --to M]`; use `--json` + `jq` for detail and `fb sheet <from> <to>` only for visual questions.
- Every mutation is logged and reversible: `fb history`, `fb history --revert <N>`. The user may be editing in EditDay.app at the same time.
- Style: authentic, calm, no SFX, light cutting, captions 1–3 words.
- Cutaways: `fb cutaways suggest`, then `fb cutaway add|list|remove`. Material: `assets/inbox/`, `fb broll "<q>"`, `fb assets search|fetch` (Brave is paid; review web licenses before publishing).
- Motion graphics: `fb motion templates`, then `fb motion add --template T --start-word N --end-word M --cue name=WORD`. Templates first, bespoke `--html` only when none fits; calm visuals, beats on words. `fb render` renders stale pieces itself.
