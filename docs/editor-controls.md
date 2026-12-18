# Fine-tuning an EditDay cut

Open a project folder with **⌘O**. A folder outside the library that disappeared before this update needs opening once. The app remembers it on later launches. For a fresh project, use **⌘N**, **⌘I**, then the local transcription and rough-cut actions in Transcript. Local transcription uses the installed Whisper model and the first talent clip.

## Inspect the edit

- Click the ruler or waveform to seek. **← / →** pause and step one frame. Click the **F** readout to enter a zero-based frame number.
- Pinch, use **⌘+ / ⌘−** or Option-scroll to zoom. Scroll to pan, drag the overview to navigate, and use **Fit** to see everything.
- The tracks show captions (CC), front and back graphics (G2 and G1), picture (V1), and linked sound. Select a clip to see its timing in **Selection**. The end frame is exclusive.

## Make a precise change

- **⌘B** splits the selected item at the playhead. Without a selection it splits picture. **⌘B → right arrow → ⌘B** isolates a frame. Press **Esc** to clear the selection.
- Drag an edge, click **−1 / +1** beside Start or End, or use **Here** to trim to the playhead. **⌥[ / ⌥]** trim start and end. **Snap** attracts drags to words, other edges and the playhead. Hold Option to bypass it.
- Drag a graphic horizontally to retime it or vertically to move between lanes. Right-click for additional actions. Double-click a row under Captions to edit text.
- **Delete** ripples a selected picture clip and its audio. On a graphic or caption it removes only that item. **⌘Z / ⇧⌘Z** undo and redo in shared project history.

## Keep the speaker clear

In **Selection → Composition**, set the range using the playhead or milliseconds. **Video** moves the whole picture. **Cutout** isolates the speaker and enables **Graphics behind speaker**. **Hidden** keeps the audio and shows the chosen color under the graphics. Adjust X, Y and scale, then **Apply**. The first cutout may take time to prepare. **Reset range** restores inherited layout for that interval. Export with **⌘R**.
