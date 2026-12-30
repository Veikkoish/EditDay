# Fine-tuning an EditDay cut

Open a project folder with **⌘O**. A folder outside the library that disappeared before this update needs opening once. The app remembers it on later launches. For a fresh project, use **⌘N**, **⌘I**, then the local transcription and rough-cut actions in Transcript. Local transcription uses the installed Whisper model and the first talent clip.

## Inspect the edit

- Click the ruler or waveform to seek. **← / →** pause and step one frame. Click the **F** readout to enter a zero-based frame number.
- Pinch, use **⌘+ / ⌘−** or Option-scroll to zoom. Scroll to pan, drag the overview to navigate, and use **Fit** to see everything. The toolbar above the lanes has a zoom slider with −/+, **Fit**, and zoom-to-selection (**⇧Z**); the **?** button opens the shortcut sheet. Toolbar: Undo/Redo, Split, Delete, Trim `[` `]`, Snap, zoom, frame readout.
- **⌘0** shows or hides the project library. With a project open it starts collapsed to a 44pt icon rail; below 1300pt wide it opens as a drawer over the left panel, at 1300pt and up as a column. Caption look is in Text → Captions → **Style**: preset swatches (one click restyles every caption), a searchable installed-font picker, size, height, text and outline colors, outline width and a background box. Under **Spoken Word**, with a sample that plays: **Highlight** (Off, Color, Box) for the word being said and its color, **Pop in** (Off, Caption, Words) and the color of **Keywords**. Each click is one undoable version; choosing a preset resets the manual tweaks but keeps the keywords.
- The tracks show captions (CC), front and back graphics (G2 and G1), picture (V1), and linked sound. Select a clip to see it at the right edge; its frames are under **Timing**. The end frame is exclusive.

## Make a precise change

- **⌘B** splits the selected item at the playhead. Without a selection it splits picture. **⌘B → right arrow → ⌘B** isolates a frame. Press **Esc** to clear the selection.
- **F** holds the picture at the playhead for 2 seconds: a **freeze frame** (also in the Timeline menu, the clip's menu and the inspector under Timing). It divides the clip, and everything later moves along. **Hold Last Picture** puts one after the clip. It is marked ❄︎, has no sound (music and voice-overs go on) and no words, and looks like the clip did at that moment. Drag its edges or use the slider in the inspector for its length; zoom keys and marks can be added to it. It has no speed and cannot be reversed. In a version of EditDay without freeze frames the picture moves there, silently and for as long.
- **Speed Ramp** (inspector under Speed, and the clip's menu) changes the speed inside a clip: **Ease In**, **Ease Out**, **Slow in the Middle** or **Faster in the Middle**. Each point has a slider, 0.25–8 times the clip's own speed; **Add Point at Playhead** adds one and × removes one. The line at the bottom of the clip shows the speed. The voice keeps its pitch, words and marks stay with the picture, and everything later moves along. While you drag a trim handle, a clip with a ramp is silent. In a version of EditDay without ramps the clip plays at one speed and has another length.
- Drag an edge, click **−1 / +1** beside Start or End, or use **Here** to trim to the playhead. **⌥[ / ⌥]** trim start and end. **Snap** attracts drags to words, other edges and the playhead. Hold Option to bypass it.
- The **pull later along** button in the toolbar (two arrows on a line) decides what deleting or trimming a V1 clip does to the rest. On, everything that starts later moves by the same amount on all tracks, music and voice-over too; sound already playing there runs on. Off, a trim leaves a gap.
- Click a row's name to hide or mute the whole row; press **H** to hide or mute the item under the pointer. Press again to bring it back. Hidden items are left out of the export.
- Drag a graphic horizontally to retime it or vertically to move between lanes. Right-click for additional actions. Double-click a row under Captions to edit text.
- **Multi-select:** **⌘-click** toggles any item, **⇧-click** extends within the lane from the primary item, **⌘A** selects the whole focused lane (text fields keep normal Select All), **Esc** clears. All selected items are outlined white.
- **Delete / toolbar trash / right-click Delete** remove the whole selection as ONE edit (one history version, one ⌘Z); pictures ripple once. **⌘C**, **⌘X** and **⌘V** copy, cut and paste the selected clips, graphics and free audio: see below. **⌘D** duplicates the selected graphic into the first free spot after it (other lane if occupied). Split, Trim, Duplicate and Move to G1/G2 act on the clicked item; Join needs 2+ adjacent pictures.
- **Copy, cut, paste** (also in the Timeline menu and on right-click): pasted clips start at the playhead and become the selection; one paste is one ⌘Z. V1 clips are inserted: a clip under the playhead is divided and everything later makes room. Several V1 clips are pasted one after the other, without the gaps between them; what was copied with them stays over the same clip. Graphics and overlay videos keep their distances and go on the track they came from, or the nearest free one; right-click a track name and **Paste Here** for that track only. Captions and linked microphones follow the footage and are not copied. It works within one project.
- **Rotation** under **Position** turns text, graphics, pictures and videos above V1 clockwise about their middle (text about its text); it catches at every 45° and can have keyframes. V1 clips have **Angle** and **Turn** instead, which keep the frame filled.
- **Delete** (single) ripples a selected picture clip and its audio. On a graphic or caption it removes only that item. **⌘Z / ⇧⌘Z** undo and redo in shared project history.

## The right edge
- Shows what is selected, always in the same order: name with hide, lock and delete, its own settings, position, sound, fades, animation, then closed groups (**Layout**, **Camera and marks**, **Crop**, **Timing**, **Details**). The groups you open stay open.
- With nothing selected it shows the whole video: background, caption style and loudness.
- An orange arrow opens the panel with the remaining settings. **Lock** locks the whole track of a graphic.
- A caption's words can be changed there: Return or leaving the field saves, empty and Return hides it.
- Click a word under **Keywords** to give it the keyword color, again to take it away. The same is in the right-click menu of a row under Captions, where keywords are bold. The mark stays on the word when it is corrected or the captions are made again.
- **Place** (Top, Middle, Bottom) appears for pictures and videos that fill less than about half of the height.

## Keep the speaker clear

**Background** at the right edge switches between **As recorded** and **Cutout**: for the selected clip, or for the whole video when nothing is selected. For more, open **Layout** there and set the range using the playhead or milliseconds. **Video** moves the whole picture. **Cutout** isolates the speaker and enables **Graphics behind speaker**. **Hidden** keeps the audio and shows the chosen color under the graphics. Adjust X, Y and scale; changes save by themselves. The first cutout may take time to prepare. **Reset range** restores inherited layout for that interval. Export with **⌘R**.

## Highlight a thing in the picture

Ask Claude Code: "highlight the trackpad in this shot", or "just the ring around it". It finds the thing, follows it and checks the result. Follow-ups work in words too (tighter, bigger, white, only from here, remove it). The mark is listed under **Highlights** in the clip's inspector, on V1 clips as well, where you can change its size, color and times or delete it.

## Steady a shaky clip

Select a clip on V1 or a video overlay and turn on **Stabilize** in the inspector. The first time, EditDay measures how the camera moved (progress and Cancel are in the inspector and the top bar). **Strength** decides how much is smoothed and how much may be cropped; the caption says how much is cropped. **Hold camera still** keeps the view of the playhead, like a tripod. The eye shows the picture as recorded. With several clips selected, a change goes to all of them. The recording itself is never changed. Command: `eday stabilize`.

## Keep the face in the frame

A horizontal recording shows its middle in a vertical video. Select the clip and turn on **Keep face in frame** under **Framing** in the inspector: the frame goes with the speaker. EditDay looks for faces once per recording (progress and Cancel are in the inspector and the top bar). The frame stands still while the face stays about where it is, and moves slowly when it does not. With several people it is the one seen largest and longest; when nobody is seen it waits where it was. Nothing happens to clips where you have not turned it on. Command: `eday reframe`.

**Show whole picture** is the other choice: the horizontal recording lies whole in the vertical video, with black above and below. Under **Background**, **Blurred picture around it** fills that with a blurred, darker copy of the clip; **Blur** sets how blurred, **Apply to All Clips** gives it to every clip. It works around a smaller or moved clip too, and each clip has its own. A cutout has a background of its own, so there it does not show. When the clip fades, the blurred copy fades with it. **All Clips → Show Whole Pictures** under Framing does it for every clip of another shape than the video. A clip that is shown whole does not follow a face. Command: `eday fit --all --blur`.

**Punch in** shows a clip a little closer, about the face, so that a jump cut looks meant. **All Clips → Punch In on Jump Cuts** does it for every other jump cut of a recording, **Remove Punch-Ins** takes them all away; each is one undo step. After more cutting, choose it again to put the pattern right. **Closer** sets how much. It never goes so close that the picture gets soft, and it leaves clips with a zoom of their own alone; the section says so. Command: `eday punch`.

## Creator styles

A style is how you edit: pacing, shape, framing, transitions, captions, overlay animations, color and sound. **Project → Save as Style…** (or `eday style save "My style"`) takes it from a finished video. Only rules are kept, never clips, words or media, and what the video does not show clearly is left out.

**Project → Edit in Style…** (or `eday style apply`, or telling the agent "edit this in my style") shows what a style contains, with a switch for each part. It is also offered on the timeline when there is footage but nothing on it yet. Such footage is put on the timeline in the order it was added, transcribed on this Mac and cut in the style's pacing, then gets the looks. A video that is already edited keeps its cuts and shape; switch on **Pacing** (`--recut`) to cut it again. **Undo** takes the edit back in one step; the transcript stays. Afterwards you see what was applied, what was not, and why.

The first style is "my style" by itself. With several, choose **Default** in the sheet, or `eday style default <name>`. Styles are small files in `~/.editday/styles/`.

## Shape and frame rate of the video

A new project asks for its shape: **9:16** (default), **4:5**, **1:1** or **16:9**. The button on the lower left of the preview (**9:16 · 30**) changes it later. It first says what will change: graphics are drawn again, crops get the new shape around the same middle, a split screen goes side by side in a wide video, and captions keep their size and move into the free part of the picture. Nothing moves in time, and it is one undo step. The phone previews and safe zones are for 9:16; other shapes show the video alone.

**Frames per second** is 24, 25, 30 (default), 50 or 60. When most of your footage has another rate, the same popover says so and offers it; nothing switches by itself. Changing it moves nothing: only later edits land on the new frames, and graphics are drawn again. Commands: `eday format 1:1`, `eday format --fps 60`.

## Export size

The export sheet offers the video's own size and **4K**, twice the pixels (2160 × 3840 for 9:16), and says how much of the footage has the detail for it. Captions and graphics are drawn for 4K. It takes several times as long, changes nothing in the project, and Publish uploads the usual size, which has to be exported too. The frame rate is the video's; the button on the preview changes it. Command: `eday render --size 4k`.

## Languages

**Spoken language** beside **Transcribe Timeline Again** (Text → Transcript) says what Whisper listens for: English by default, any language its model knows, or **Detect the Language**. Change it, then transcribe again. The language of new projects is in Settings → Speech and in the New Project sheet. Word fixes belong to the language they were made in and come back with it.

Pauses are cut in every language. Repeated sentences are found in languages that write spaces between words; in Japanese, Chinese and Thai, cut them by hand.

The globe button in Text → Captions chooses the language on screen: **As Spoken** or a translation. **Add Translation** starts an empty one; double-click a caption to write its text (empty keeps the caption before it on screen), or ask Claude in the chat to translate them all. The original stays under each line. Subtitles and the export use the language that is shown. Words of a translation do not light up one by one.

**Subtitle File → Import Subtitles…** in the same place takes an `.srt` or `.vtt` file: its lines become the captions, timed as in the file, and you can edit, move and trim them. What lies past the end of the video is left out or cut short, and a message says so. **Import as Translation** puts a file in another language beside the captions instead, matched by time. While a file is in, only its captions show; **Use Automatic Captions** takes them away and everything is as before. One undo step each.

**Cover:** Timeline → **Use This Frame as Cover** chooses the frame at the playhead, with its captions and graphics, as the picture that stands for the video. The export sheet shows it, and Export saves it as a `.jpg` beside the video, in the same size. It stays on its moment when you edit; if that moment is cut, the nearest frame left is used and the export sheet says so. It is not uploaded by Publish: choose it by hand on the platform.

## Split screen

Select a photo, video or graphic and choose **Shows on → Top half** or **Bottom half** under **Layout** in the inspector. For as long as it shows, the speaker keeps the other half, with the face in the frame when EditDay finds one (it looks once per recording). **Its part** sets how much of the picture it gets, **Gap** leaves a line between the two in the color of the layout there, black by default. Captions sit between the parts and go back to their place afterwards. Moving, trimming or deleting the item takes the split along. It starts and ends with a cut; the item's own fades and animations run inside its part. A graphic is drawn again for its part. **Left half** and **Right half** are offered for wide videos. Command: `eday split <id> top`.

## Place, turn, mirror and fade a clip

Select a clip on V1. Under **Position** in the inspector, **Size**, **Opacity**, **Horizontal** and **Vertical** work as for an overlay; around a smaller clip it is black, the color of its layout, or a blurred copy (**Background**). Once a clip has a place, drag it or its lower-right handle in the preview. **Angle** levels a crooked picture and the **Turn** buttons turn it by 90° or flip it left to right or top to bottom. A turned picture is enlarged just enough to fill the frame, so no black corners show; a sideways recording turned upright fits exactly. Marks and a cut-out person go along. **Reset** puts it all back, except the fades and the framing.

**Fades** fade the picture from and to what is behind it, not the sound. They stay at the clip's ends when you trim or reverse it; a split leaves **In** on the first piece and **Out** on the last. Where there is a transition, that shows instead of the fade, and the section says so. With several clips selected only what you move changes on all of them. A clip moved to a video track keeps its place and fades; turn and flips have to be off first. Command: `eday set V1:<id> scale=0.6 rotation=90 flipX=on fadeIn=0.5`.

## Transitions

Clips on V1 follow each other with a plain cut. To change one, select the clip after the cut and choose a kind under **Transition** in the inspector: **Dissolve**, **Dip to Color**, **Slide**, **Zoom** or **Whip Blur**. Set its length, and the color or the way it moves. **Apply to All Joins** puts the same one at every cut, **Remove All** goes back to plain cuts; each is one undo step. Nothing on the timeline moves and sound still cuts at once. While two pictures show, the one that is waiting or leaving stands still, so footage you cut away never appears. A small mark on V1 shows where a transition is and a line how long it lasts; click it to select the clip, right-click for another kind. A short clip gets a shorter transition, and the inspector says so.

## Graphics and pictures coming in and going out

An overlay is simply there from its first frame to its last. Under **Fades** in the inspector it can fade; under **Animation** it can also **Slide**, **Pop** (grows the last bit, a touch too large for a moment) or **Scale** (grows from nothing). A text can also **Type** itself letter by letter as it comes in: Length is the time from the first letter to the last, up to 8 s. They are chosen separately for **In** and **Out**, each with a length. The arrows set the way a slide moves. When both do not fit they are shortened, and the section says so. They stay at the ends when you trim; a split leaves In on the first piece and Out on the last. The frame in the preview shows the resting place. **None** means none: the text is all there on the first and the last frame. Text cards made before this have a short fade of their own, shown as **Soft**; choose None to remove it. A text card is drawn again once when this changes. Command: `eday set <id> animateIn="slide up 0.4"`.

## Panels and color
- **Text, Media, Graphics, Blender, Colors, Mixer and Agent** in the top bar show or hide the panels left of the preview, two at a time. Most open in place of Text; closing them brings Text back.
- **⌘7** shows the agent: say what to change and Claude Code edits this project while you watch (it needs to be installed and logged in). “This” and “here” are the selection and playhead when you send. **Return** sends, **⇧Return** starts a new line, the square stops it. EditDay commands on this project run by themselves; everything else, such as publishing or anything paid, asks first. Each edit has **Undo**, or **Go Back** when later edits follow it. Each answer ends with its time, tokens and price; the price is Claude Code's estimate at API prices, which a subscription is not billed for.
- When the agent meets something EditDay cannot do, or you say “add this to the todo list”, it writes a line to `~/.editday/todo.md` (`eday todo list` shows it), for a coding agent to pick up.
- Each conversation has a tab; **+** starts another, and several can work at once. A closed tab stays under the clock button. Right-click a tab to delete its conversation for good. All of them are kept with the project, and Settings shows how much space they take.
- **File → Media from Phone…** connects your own server (address and a code from it), lists what the phone sent and adds it: videos become footage beside the timeline, photos and sound go to Media. A phone button in the left rail shows when something new waits. Nothing is downloaded by itself, and EditDay works the same when the server is off.
- **⌘6** shows Colors. **Clip** grades the selected clips (or the one at the playhead), **Footage** every clip of the same file, **Video** one look over the footage. **Applies To** in Video lists your files: untick one to keep the look off it, tick a photo to include it. In Clip, the line at the top says what the clip gets from the whole video (**Video grade: Cinematic 70%**), with **Edit** to change it there; untick it to keep it off that clip. A look that is on the whole video has a dashed frame in Clip, one on the clip itself a solid one. Each release of the mouse is one undo step.
- With several clips graded together, only the control you move is set on all of them; **Reset** clears it on all of them.
- Sliders: double-click resets, click the number to type, hold Option for fine steps. Wheels: drag for the tint, the bar below for the level. Curves: click to add a point, drag to bend.
- The wand corrects exposure and white balance. In **Video** it corrects every clip on its own; the values are in **Clip**. The eye, or **⇧⌘D**, compares with the ungraded picture; exports always include the grade.
- **Apply to Timeline**, under a chosen look, moves it from the clip to the whole video; each clip keeps its corrections.
- **LUT → Import LUT…** puts a `.cube` file on what you are grading: the clip, all clips of the file, or the video. It is copied into the project. **Strength** goes from 0 to 100. It is drawn after Light, Color, Wheels and Curves and before the look, and never on captions or graphics. It works on normal (Rec.709) colors: a LUT made for log footage looks wrong on footage that is not log. A look you save takes its LUT along. If the file goes missing the video is drawn without it, and the panel and the export sheet say so. Command: `eday grade lut <file> [video|clips|ids] --amount 0.6`.
- **⋯** copies, pastes, resets or saves the grade, or puts it on every clip. Looks you save appear in every project; right-click one to delete it. In Claude Code, ask for the look in words ("make it cinematic"); it uses `eday grade`.

## Text tab
- **⌘5** shows the Titles tab. Type the text (or leave it empty for the preset's sample), then click **Title**, **Lower third** or **Big word**: a 3 s card is added at the playhead (one undo step) and selected, and the right edge shows its text, color, size and alignment; everything else is in the Graphics panel. Needs footage; the buttons are disabled otherwise.
- A selected text has a frame around its letters in the preview. Drag a **side** to make the box wider or narrower: the lines break anew and the letters keep their size. A centered text grows to both sides, a left or right aligned one away from its edge. Drag the **corner** for the size, the middle to move it. **Size** in Quick settings is the only size there is and shows while you drag. **Horizontal** 0 % is the middle of the video. Under it in Quick settings, **Background** puts a box behind the text, with its color, opacity, corners and padding while it is on, and **Outline** sets the line around the letters (0 = none) and its color; a text can have both. The same settings are in Graphics → **Background and outline**. Command: `eday set <id> values.width=60 values.align=left values.box=on values.boxOpacity=50`.

## Images tab
- Searches Openverse and Brave together; choosing one source shows the same words from there without paying again. Every result says how many pixels it has. Brave costs a little for each new search and needs a key.

## Graphics and Blender panels
- **Graphics (⌘8):** a card for every graphic in the video, with all its settings under it. **Add** makes a new one from a template. **Use These Colors in Every Graphic** copies its colors to the others in one undo step.
- **Blender:** a card for every 3D shot. Try quality, samples, light, zoom and background with **Preview This Frame**, which changes nothing in the video. The test frame shows in the top bar, where it can be cancelled; closing the project stops it. **Render** makes the whole shot and swaps it in. Settings you have not rendered stay in the panel until you render or press **Reset**.
- Select a graphic to change its text, its rows (labels, events) and its **Look**: text, accent and line color, line width. The names are the same for every graphic, also for the ones the agent makes when it follows the page rules.
- `eday blender frame <clip> --at 1.5 --samples 32` makes one full-size frame of a Blender shot, to judge it before a long render.

## Audio tab and track volume
- **⌘1 / ⌘2 / ⌘3 / ⌘4 / ⌘5** show Transcript, Captions, Media, Audio, Titles in the left panel (Window menu area, also in the ⌘/ sheet).
- **Audio tab:** music browser (Catalog, Local, platform links). After a catalog search, the **Artist** menu filters the results by creator; the person-plus button asks Openverse for more by that artist; the x returns to the normal search. **Add Audio…**, **Align Mic…** (aligns a separate recording to the camera audio automatically) and **Mixer…** sit under the list.
- **Audio tab → Sound Effects:** choose what the sound is for (Click for text, Whoosh for zooms, Shutter for B-roll…) or search with a short word. ▶ plays it, ⊕ puts it at the playhead: a click starts there, a whoosh or riser is loudest there. It is trimmed, set under your voice and moves with its footage on later cuts. Your own files in `~/Movies/sfx` (folder button) come first; the others are free CC0 sounds from the web, need no credit, and are kept in that folder once used. Whether they fit is for your ears: the choice goes by name and length.
- **Record** puts a red row under the others and draws the waveform while you speak. **Leave out speakers** keeps what the Mac's speakers play out of the recording; with headphones it changes nothing.
- **Mixer** (also in the timeline toolbar): one card per sound row with **M** (mute), **S** (hear only this row; listening only, never saved or exported), a level and a meter; start, fades and platforms are under "…". **Final loudness** sets the LUFS of the export; until you choose one, quiet videos are raised and loud ones left alone. The preview follows it once the video has been exported. A row moves with the differences between its clips kept.
- **Lower under speech** (Mixer card, or Speech in the inspector of a sound): the music goes down while somebody speaks and comes back in pauses of 2.5 s or more. It follows every later cut. Speech is the transcript's words that are heard, and whole voice-overs; mark an imported narration with **This is a voice**. Without a transcript the music stays low under all of every clip with sound, and the panel says so.
- **Enhance voice** (Mixer): clearer, more even speech, as loud as before, with an amount from 1 to 100 % (50 % when switched on; off by default). It is for the camera, linked microphones and voice-overs, not for music or the sound of overlays. The first time, and after changing the amount, each recording is prepared in the background; until then you hear it as recorded and the Mixer says so. An export always has it.
- **Volume over time:** double-click a sound on the timeline to add a volume point, drag points up, down or along, right-click one to remove it. The inspector's **Here** slider sets the volume at the playhead. Points belong to the sound and move with it. The shaded part of the waveform is what fades, points and ducking take away.
- **Timeline audio rows (A2, A3…):** speaker button mutes; the slider sets -60 to 0 dB. Dragging previews only; releasing saves one undoable edit.
