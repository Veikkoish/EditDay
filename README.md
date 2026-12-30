# EditDay

A Mac video editor for Shorts, Reels and TikTok. Edit in the app, or tell Claude Code what you want and watch it change the same project.

## What it does

- **Rough cut:** transcribes your footage and cuts silences and retakes.
- **Captions:** word-by-word styles, keywords, translations, and `.srt` import and export.
- **Picture:** overlays, split screen, transitions, speed ramps, zooms, stabilization, color grading and LUTs.
- **Sound:** a mixer, voice-overs, voice enhancement, music that goes down under speech, and sound effects.
- **Graphics:** text cards, motion templates, and shots of your own Blender models.
- **Safe zones:** shows what each platform's buttons and text will cover.
- **Export:** HD or 4K, with publishing to YouTube, Instagram and TikTok once you add your own API credentials.

There is also an iPhone app that sends photos and videos to a project through [your own server](server/README.md).

## Get started

You need macOS 26, Xcode 26 and [Homebrew](https://brew.sh).

```bash
./scripts/bootstrap.sh               # installs ffmpeg, whisper.cpp and XcodeGen
./build.sh                           # builds EditDay, puts it in Applications and opens it
swift run eday doctor                # says what is still missing
./scripts/install-claude-skill.sh    # optional: teaches Claude Code to use EditDay
```

API keys are optional. To add some, copy `.env.example` to `.env` and fill in the ones you want.

## Use the command line

```bash
swift run eday new "my video"
swift run eday ingest clip.mov
swift run eday transcribe
swift run eday roughcut
swift run eday render
```

`swift run eday --help` lists everything else.

## Read more

[How to use the editor](docs/editor-controls.md) · [Architecture](docs/ARCHITECTURE.md) · [Modules](docs/MODULES.md) · [Decisions](docs/DECISIONS.md)

## Status

A personal project, in active development. Expect rough edges.

## License

[MIT](LICENSE). Music, sound effects, pictures and LUTs you add keep their own licenses.
