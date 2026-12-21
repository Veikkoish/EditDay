# EditDay project: {{title}}

Edit this video with `eday`, never by editing files directly. Start with `eday status`. The full workflow is in the global `editday` skill.

- Flow: `eday transcribe` (auto-links a matching script) → `eday roughcut --dry-run` → `eday roughcut` → `eday captions` → `eday render --preview` → `eday render`.
- Read the words with `eday transcript [--from N --to M]`; use `--json` + `jq` for detail and `eday sheet <from> <to>` only for visual questions.
- Every mutation is logged and reversible: `eday history`, `eday history --revert <N>`. The user may be editing in EditDay.app at the same time.
- Style: authentic, calm, no SFX, light cutting, captions 1–3 words.
- Cutaways: `eday cutaways suggest`, then `eday cutaway add|list|remove`. Material: `assets/inbox/`, `eday broll "<q>"`, `eday assets search|fetch` (Brave is paid; review web licenses before publishing).
- Motion graphics: `eday motion templates`, then `eday motion add --template T --start-word N --end-word M --cue name=WORD`. Templates first, bespoke `--html` only when none fits; calm visuals, beats on words. `eday render` renders stale pieces itself.
