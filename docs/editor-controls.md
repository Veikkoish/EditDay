# Fine-tuning an EditDay cut

Open a project folder with **⌘O**. A folder outside the library that disappeared before this update needs opening once. The app remembers it on later launches. For a fresh project, use **⌘N**, **⌘I**, then the local transcription and rough-cut actions in Transcript. Local transcription uses the installed Whisper model and the first talent clip.

## Inspect the edit

- Click the ruler or waveform to seek. **← / →** pause and step one frame. Click the **F** readout to enter a zero-based frame number.
- Pinch, use **⌘+ / ⌘−** or Option-scroll to zoom. Scroll to pan, drag the overview to navigate, and use **Fit** to see everything. The toolbar above the lanes has a zoom slider with −/+, **Fit**, and zoom-to-selection (**⇧Z**); the **?** button opens the shortcut sheet. Toolbar: Undo/Redo, Split, Delete, Trim `[` `]`, Snap, zoom, frame readout.
- **⌘0** shows or hides the project library. With a project open it starts collapsed to a 44pt icon rail; below 1300pt wide it opens as a drawer over the left panel, at 1300pt and up as a column. Caption size and height are in Inspector → Style (right of the preview).
- The tracks show captions (CC), front and back graphics (G2 and G1), picture (V1), and linked sound. Select a clip to see its timing in **Selection**. The end frame is exclusive.

## Make a precise change

- **⌘B** splits the selected item at the playhead. Without a selection it splits picture. **⌘B → right arrow → ⌘B** isolates a frame. Press **Esc** to clear the selection.
- Drag an edge, click **−1 / +1** beside Start or End, or use **Here** to trim to the playhead. **⌥[ / ⌥]** trim start and end. **Snap** attracts drags to words, other edges and the playhead. Hold Option to bypass it.
- Drag a graphic horizontally to retime it or vertically to move between lanes. Right-click for additional actions. Double-click a row under Captions to edit text.
- **Multi-select:** **⌘-click** toggles any item, **⇧-click** extends within the lane from the primary item, **⌘A** selects the whole focused lane (text fields keep normal Select All), **Esc** clears. All selected items are outlined white.
- **Delete / toolbar trash / right-click Delete** remove the whole selection as ONE edit (one history version, one ⌘Z); pictures ripple once. **⌘D** duplicates the selected graphic into the first free spot after it (other lane if occupied). Split, Trim, Duplicate and Move to G1/G2 act on the clicked item; Join needs 2+ adjacent pictures.
- **Delete** (single) ripples a selected picture clip and its audio. On a graphic or caption it removes only that item. **⌘Z / ⇧⌘Z** undo and redo in shared project history.

## Keep the speaker clear

In **Selection → Composition**, set the range using the playhead or milliseconds. **Video** moves the whole picture. **Cutout** isolates the speaker and enables **Graphics behind speaker**. **Hidden** keeps the audio and shows the chosen color under the graphics. Adjust X, Y and scale, then **Apply**. The first cutout may take time to prepare. **Reset range** restores inherited layout for that interval. Export with **⌘R**.
