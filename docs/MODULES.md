# Module map

Where things live. Read this instead of grepping around. Dependency rules: `ARCHITECTURE.md` §1.
Each module has a matching `Tests/<Module>Tests`. Test one module: `swift test --filter <Module>Tests`.

| Module | Owns | Look here for |
|---|---|---|
| `EditDayCore` (Foundation only) | The data model and pure logic | `Model/` project types (cuts, cutaways, captions, anchors); `Persistence/` project.json (`ProjectLimits` refuses impossible times), locks, history snapshots, `ProcessRunner` (external tools; `RunningTools` stops them when we are interrupted); `Text/` transcript correction, script matching, caption grouping; `Timeline/` cut editing, render timeline, `GraphicFootprint` (canvas frame of a cutaway graphic), precision edits, `TimelineSelection`, `RetakeDetector` + `RetakeCue` (abandoned takes for the rough cut); `Platforms/` platform presets; `Style/` caption style, defaults for new projects; `Model/PlaybackSpeed` + `ColorAdjust` (clip speed and picture tweaks on `Cut`) |
| `EditDayMedia` | AVFoundation compositing, audio | `Render/` CompositionBuilder (+Audio, +Cutaways, +Cutout), `EditDayCompositor+Color` (HDR → 709), `PhotoColor` (photos → sRGB), mastering, export writer; `Audio/` loudness, limiter, silence detection, `AudioInputDevices` + `AudioRecorder` (input list, m4a capture), `AudioStitcher` (joins take segments into one m4a); probing, hashing, disposable hash/poster caches; `HoverScrubFrames` (in-memory hover-scrub frames for media tiles); `FrameStats` (auto-adjust sampling); compositor `+Adjust` colour filters |
| `EditDaySpeech` | Transcription engines | Apple Speech, whisper.cpp, word splitting |
| `EditDayVision` | Vision/frame analysis | Person matte, face presence, frame sampling, OCR, perceptual hash, following a region through a video (`Tracking/`) |
| `EditDayGraphics` | Caption and motion rendering | `CaptionRasterizer`, `StyleLoader`, `Motion/` alpha video writing (render guard: frame cap + wall budget), `text-card` template; `Blender/` headless runner, frame encoder, still sheets, with its Python in `Resources/blender/` |
| `EditDayServices` | All network and external APIs | `Search/` Brave, GIPHY, Openverse; `Music/` local music folder scan; `Publish/` YouTube, TikTok, Instagram clients; `OpenAI/`; `Usage/` ledger and pricing; `Storage/`; `Secrets` |
| `EditDayEval` | Quality metrics | WER, cut/caption/cutaway metrics, safe-zone check (captions and transformed cutaway graphics via `GraphicFrames`), `EvalReport` |
| `EditDayPipeline` | Use cases tying everything together | `UseCases/` new/open/rename/ingest/status/doctor, one-time project folder migration; `Speech/` transcribe and captions; `Render/` render project, roughcut planning, layers, `ExportChecks` (missing or unreadable files, gaps, captions), `SubtitleExport` (Core `Text/Subtitles`) (what `eday check` and the export sheet warn about); `Cutaways/` suggest, search, footage index; `Motion/`; `Publish/` publishers and social uploads; `Session/` ProjectSession, history, file watching, `VoiceRecording` (3-2-1 countdown + record to an audio track; pause, resume from take end, replace from playhead) + `VoiceTake` (segment overwrite math), `QuitWarning` (what quitting would lose), `LeftoverFiles` (half-made files of cut-off work, removed on open and after an export; `OpenFiles` tells what is in use), `WaveformSpan` + `LinkedWaveform` (what sound to draw where); `Agent/` what `eday` edits and reports for an agent (`AgentEdits`, `AgentField` = `eday set` keys, `HereReport`, `TimelineReport`); `UseCases/EditorSuggestions` deterministic suggestions; `Session/ProjectSession+Suggestions` accept, dismiss, show again (the app's Review tab and `eday suggest`) |
| `App/EditDayUITests` | XCUITest E2E | `EditorTestCase` (shared launch, a fresh fixture project per test, helpers), `EditDayUITests` (the tests); `scripts/ui-test.sh`; fixture from `scripts/make-ui-fixture.sh` |
| `eday` | CLI | One `*Commands.swift` per command group. Thin: parse args, call a Pipeline use case, print ≤30 lines |
| `App/EditDay` | SwiftUI app | `ViewModels/` (ProjectModel, TimelineModel, PlaybackController, publish models); `Views/` (`RecordBar` voice-over record control, `ContentView` layout, `AppChrome` header/rail/library, `Timeline/TimelineToolbar`, `StyleInspector`); `Snapshot/` for `--snapshot` UI tests (`SnapshotScratch` holds scratch-copy helpers; `window-min`, `window-full`, `timeline-tall` drawn from Core `EditorLayout`); `ProjectModel+Edits` holds transcript/caption/history edits |

## Which module does a change touch?

| Change | Start in | Usually also |
|---|---|---|
| Caption wording, grouping, corrections | Core `Text/` | Pipeline `Speech/` |
| Caption look | Graphics, Core `Style/` | Media `Render/` |
| Clip speed | Core `Timeline/ClipSpeedEditing` (later clips, overlays and captions follow the footage) | Pipeline `Session/ProjectSession+Picture` |
| Cuts, roughcut, timeline math | Core `Timeline/` | Pipeline `Render/PlanRoughcut` (one recording, or the timeline via Core `TimelineRoughcut`), `Render/ApplyCutList` (explicit cut list + linked recording) |
| Transcribing the edited timeline | Core `Timeline/TimelineTranscript` (each `Word.source` names its clip) | Pipeline `Speech/TranscribeTimeline`, Media `Render/TimelineAudio` |
| Damaged or missing `words.json` made again on open | Core `Text/TranscriptCorrector`, `ManualCorrections` | Pipeline `Speech/TranscriptRepair` |
| Damaged `project.json` back from `.history` | Core `Persistence/ProjectStore+Damaged` (wording: `ReadableDecoding`) | Pipeline `HistoryService.restoreDamaged`, `ProjectLibrary.damaged`; App `AppModel.restore` |
| Repairing what recognition got wrong (made-up sentences in silence, crammed words, missed repeats) | Core `Speech/` (`InventedSpeech`, `PiledUpWords`, `MissedSpeech`) | Pipeline `Speech/CheckTranscript` |
| Progress of heavy work (top bar) | App `ViewModels/WorkTracker`, `Views/WorkIndicator` | The use case takes a `progress` closure (0…1); begin/end it on `ProjectModel.work` or `AppModel.work` |
| Marks that follow a thing | Core `Model/MarkPath`, `Model/AffineMap`; Vision `Tracking/RegionTracker` (every frame against the pointed-out one); Media compositor `clipMarks` (V1) and `HighlightRaster` | Pipeline `Masks/` (clip lookup and clocks, following, `eday look`, check sheet), CLI `MaskCommands`; app `Views/Timeline/ClipHighlights` (V1) and `HighlightList`; ADR 0034 |
| Steadying shaky clips (`eday stabilize`, inspector Stabilize) | Core `Model/Stabilization`, `Timeline/CameraMotion`, `Timeline/SteadyPath` (smoothing, crop); Vision `Tracking/MotionAnalyzer` | Media `Render/SteadyPicture`, drawn in the compositor only (`upright`); Pipeline `Stabilize/` (`derived/stabilization`, measured once per file); App `StabilizeModel`, `StabilizeSection` |
| Reversing clips | Core `Timeline/ReverseClip` (`+Overlay`: keyframes, camera and highlights), Media `MediaReverser`, Pipeline `Session/ProjectSession+Reverse` (files in `media/reversed/`, each with a sidecar naming its original) | App `TimelineModel+Clips` |
| Camera moves and marks on photos/videos | Core `Model/CameraKeyframe`, `Model/PictureHighlight`, `Timeline/CameraPath` (presets, stops) | Media compositor `+Camera`, Pipeline `Session/ProjectSession+Camera`, agent edits in `Agent/AgentEdits+Picture`; app `Views/Timeline/PictureEditor` + `HighlightList`, `ViewModels/ProjectModel+Camera` |
| Sound that moves with its footage on cuts, inserts and speed changes | Core `Timeline/AudioRipple`, `Timeline/ExtractedSound` (`ProjectAudioTrack.origin`) | called from `PrecisionPicture.ripple`, `ClipSpeedEditing` |
| Extracting, cleaning or finding sounds | Media `Audio/` (extractor, cleaner, sound finder) | Pipeline `Session/ProjectSession+ExtractAudio` (new files in `assets/audio/`, own track); app `Views/Timeline/ExtractAudioSheet` |
| Preview while trimming | Pipeline `PreviewBuilder.makeTrimItem`, App `PlaybackController` (Trimming), `TimelineModel+Clips` | |
| Dragging a multi-selection | Core `Timeline/PrecisionGroupMove` (`PrecisionEdit.moveMany`) | App `TimelineModel+GroupDrag`, `ImportedAudioLane` |
| Timeline tracks: audio rows, deleting tracks | Core `Timeline/AudioLanes`, `Timeline/OverlayTracks`, `EditorTrackState` | App `TimelineModel+Tracks` |
| Blender shots (`eday blender`) | Pipeline `Blender/` (`BlendFinder`; `BlenderShots`: add, render, frame (one full-size frame), run, one-offs; `BlenderWorkspace` cache; `BlenderJobBoard` progress and cancel across processes; `BlenderGC`), `Session/ProjectSession+Blender` | Core `Model/BlenderRecipe`, `Timeline/BlenderUse`; Graphics `Blender/` and `Resources/blender/*.py` (camera, look, moves); App `ViewModels/BlenderJobsModel` |
| Finding pictures (Images tab, `eday assets`) | Pipeline `Cutaways/ImageSearch` (app; asks every source at once and keeps what each found), `Cutaways/AssetSearch` (shared) | Services `Search/` (clients, downloader, `HTTPTransport`); App `ViewModels/ProjectModel+Images`, `Views/ImagePanel` |
| Cutaways | Pipeline `Cutaways/` | Core `Model/Cutaway`, Media `CompositionBuilder+Cutaways` |
| Colour grading (`eday grade`, Colors panel) | Core `Color/` (`GradeMath`, looks, scopes, auto) | Media `Render/GradeStage`, `FrameStats`; Pipeline `Color/`, `Agent/AgentEdits+Grade`; App `ColorModel`, `Views/Color/`; skill `editday-color` |
| Top bar panels (Text, Sources, Colors, a new one) | Core `Timeline/Editing/PanelArrangement` | App `ViewModels/PanelsModel`, `Views/WorkPanels`, `LeftPanelSplit` |
| Export, audio, loudness | Media `Render/`, `Audio/` | Pipeline `Render/` |
| Publishing | Services `Publish/` | Pipeline `Publish/`, `eday` publish commands, app publish models |
| UI behavior | `App/EditDay/Views`, `ViewModels` | Pipeline `Session/` if state or persistence is involved |
| What `eday here` sees (selection, playhead) | Core `Persistence/EditorUIState`, App `ViewModels/UIStatePublisher` | Pipeline `Agent/HereReport` |
| Hiding and muting (row names, H) | Core `Timeline/Editing/ItemVisibility`, `EditorTrackState`; `timeline` = what is drawn, `editing` = with hidden overlays, for edits and collisions | App `Views/Timeline/` row headers; fields `hidden` in `Cut` and `Cutaway` |
| Pulling later items along on delete and trim | Core `Timeline/PrecisionRipple` | `AudioRipple`; App `TimelineModel.pullsLater` |
| Voice-over recording | Pipeline `Session/VoiceRecording`, `VoiceCapture` (chooses the recorder) | Media `Audio/AudioRecorder`, `EchoFreeRecorder`, `AudioOutput`; App `Views/RecordBar`, `Timeline/VoiceTakeLane` |
| Right edge (inspector) | App `Views/Timeline/SelectionInspector` (`InspectorView`), `InspectorParts`, `PictureInspector` | Core `Model/PictureBackground`, `Timeline/GraphicFootprint`; snapshot `inspector` |
| Graphics panel | App `Views/GraphicsPanel`, `ClipCard`, `Timeline/MotionInspector` | Pipeline `Motion/MotionField`, `Session/GraphicStarter`; snapshot `graphic` |
| Blender panel | App `Views/BlenderPanel`, `ViewModels/BlenderPanelModel`, `BlenderJobsModel` | Pipeline `Blender/BlenderShotDraft` (what is tried out), `BlenderShots`; snapshot `blender` |
| Mixer | App `Views/Mixer`, `MixerParts` | Core `Model/ProjectAudio`, `AudioSolo` (listening only); Pipeline `Session/SoundMeter`; snapshot `mixer` |
| Settings of motion graphics | Pipeline `Motion/MotionSettings` (schema, checks), `Motion/MotionField` (what an editor shows) | Graphics `Resources/motion/templates/` (README = names shared by all); App `Timeline/MotionInspector`, `MotionFieldControls`; snapshot `graphic` |
| Todo list for EditDay itself (`eday todo`) | Core `Persistence/TodoList` | `~/.editday/todo.md` |
| Agent chat (panel) | Core `Agent/` (`AgentPolicy` = what runs without asking, `AgentEvent`/`AgentMessage` wire format, `ChatLog`, `ChatStore` = the conversations of a project, `AgentUsage` = tokens and cost) | Services `ClaudeCode/` (the program); Pipeline `Agent/AgentChat` (one message); App `AgentTabs` (open conversations), `AgentModel` (one of them), `Views/AgentPanel`, `Views/AgentTabBar`; `project.yml` target `EdayTool`; snapshots `agent`, `window-agent` |
| Media from the phone (`eday inbox`, Media from Phone…) | `server/` (Python, its own tests), `EditDayInboxKit` (messages, address rules, parts, sending; macOS and iOS) | Services `Inbox/InboxDownload`; Pipeline `Inbox/`; App `InboxModel`, `Views/InboxSheet`; snapshot `inbox`; iPhone: `App/EditDayPhone` (scheme `EditDayPhone`, `--show <screen>` in debug builds), `App/EditDayPhoneShare` (share sheet, only copies files); `server/tests/messages.json` is read by both sides |
| Settings of a motion graphic (`eday set`, inspector) | Pipeline `Motion/MotionSettings` | App `Views/Timeline/MotionInspector` |
| New CLI command | `eday` | Pipeline `UseCases/` |

Rules of thumb: logic goes in Core or Pipeline, never in `eday` or the app. Anything touching the network goes in Services.
Keep this file current: when a folder is added, moved or removed, update its row in the same commit.
