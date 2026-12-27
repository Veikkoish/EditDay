import AVFoundation
import os
import XCTest

/// Drives the real app against disposable fixture projects. Shared launch and helpers: `EditorTestCase`.
///
/// Fixture timeline: 14 words, one photo overlay on words 6-9, one video clip, one 6 s sound starting at 1 s.
final class EditDayUITests: EditorTestCase {

    // MARK: - Playback and layout

    func testPlayPauseToggles() {
        let play = app.buttons["play-pause"]
        XCTAssertEqual(play.label, "Play")
        play.click()
        XCTAssertTrue(waitFor { play.label == "Pause" }, "playback did not start")
        shot("playing")
        play.click()
        XCTAssertTrue(waitFor { play.label == "Play" }, "playback did not pause")
    }

    func testTranscriptDividerDrags() {
        let divider = app.groups["left-panel"].descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Resize panels'")).firstMatch
        XCTAssertTrue(divider.exists, "divider missing")
        let before = divider.frame
        // The panels sit side by side in a wide window and stacked in a narrow one: move along both axes.
        // Side by side it stops where the right panel is at its minimum width, so it may not follow all the way.
        drag(divider, by: CGVector(dx: 60, dy: 60))
        XCTAssertTrue(waitFor { max(divider.frame.minX - before.minX, divider.frame.minY - before.minY) > 10 },
                      "divider did not follow the drag")
        shot("divider-dragged")
    }

    // MARK: - Transcript and captions

    func testCutWordsAndUndo() {
        let target = word(3)
        XCTAssertEqual(target.value as? String, "kept")
        target.click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitFor { target.value as? String == "removed" }, "word was not cut")
        shot("word-cut")
        undo()
        XCTAssertTrue(waitFor { target.value as? String == "kept" }, "undo did not restore the word")
        redo()
        XCTAssertTrue(waitFor { target.value as? String == "removed" }, "redo did not re-cut the word")
    }

    func testWordEditInPlace() {
        let target = word(2)
        let before = target.label
        target.click()
        waitOutDoubleClick()
        target.doubleClick()
        let field = app.textFields["word-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "word editor did not open")
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("zebra")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitFor { target.exists && target.label == "zebra" }, "word not renamed (was \(before))")
        shot("word-edited")
        undo()
        XCTAssertTrue(waitFor { target.exists && target.label == before }, "undo did not restore the word")
    }

    func testSuggestionIsVisitedDismissedAndBroughtBack() {
        openTab("Review", in: "left-panel")
        let opening = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'suggestion-hook'")).firstMatch
        XCTAssertTrue(opening.waitForExistence(timeout: 5), "the opening is not suggested")
        opening.click()
        app.groups["left-panel"].buttons["Dismiss"].firstMatch.click()
        XCTAssertTrue(waitFor { !opening.exists }, "the suggestion was not dismissed")
        let again = app.buttons["suggestions-restore"]
        XCTAssertTrue(again.waitForExistence(timeout: 5), "nothing offers to bring it back")
        shot("suggestions-dismissed")
        undo()
        XCTAssertTrue(waitFor { opening.exists && !again.exists }, "undo did not bring the suggestion back")
        openTab("Transcript", in: "left-panel")
    }

    /// Opens the tab only: a search would ask a real service.
    func testImagesTabWaitsForAQuery() {
        app.typeKey("3", modifierFlags: .command)
        let tab = app.buttons["Images"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "Media has no Images tab")
        tab.click()
        let field = app.textFields["image-query"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field")
        let search = app.buttons["Search"].firstMatch
        XCTAssertFalse(search.isEnabled, "an empty search can be sent")
        field.click()
        app.typeText("coil")
        XCTAssertTrue(waitFor { search.isEnabled }, "a typed query cannot be sent")
        XCTAssertFalse(app.buttons["image-result"].exists, "typing alone searched")
        shot("images-tab")
    }

    func testCaptionEditSavesAndShowsEdited() {
        openTab("Captions", in: "left-panel")
        let caption = app.staticTexts.matching(identifier: "caption-text").firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 10), "no caption rows")
        let before = text(of: caption)
        caption.doubleClick()
        let field = app.textFields["caption-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "caption editor did not open")
        field.click()
        app.typeKey(.rightArrow, modifierFlags: .command)
        app.typeText(" edited")
        shot("caption-editing")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitFor(timeout: 8) { caption.exists && self.text(of: caption) == "\(before) edited" },
                      "caption did not save")
        XCTAssertTrue(app.staticTexts["edited"].firstMatch.exists, "the caption is not marked as edited")
        shot("caption-saved")
    }

    private func openCaptionStyle() {
        openTab("Captions", in: "left-panel")
        openTab("Style", in: "left-panel")
    }

    func testSaveAsDefaultStylesNewProjects() {
        openCaptionStyle()
        let boldBox = app.buttons["Bold Box caption style"]
        XCTAssertTrue(boldBox.waitForExistence(timeout: 5), "caption presets missing")
        boldBox.click()
        let chosen = app.buttons["Bold Box caption style, current"]
        XCTAssertTrue(chosen.waitForExistence(timeout: 8), "preset was not applied")
        let save = app.buttons["Save as Default"]
        XCTAssertTrue(scroll(app.descendants(matching: .any)["caption-style"].firstMatch, to: save), "Save as Default is out of reach")
        save.click()
        XCTAssertTrue(app.staticTexts["Default saved"].waitForExistence(timeout: 5), "default was not saved")
        shot("caption-default-saved")

        app.typeKey("n", modifierFlags: .command)
        let name = app.sheets.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "New Project did not ask for a name")
        name.click()
        name.typeText("styled")
        app.sheets.buttons["Create"].click()
        let title = app.staticTexts["project-title"]
        XCTAssertTrue(waitFor(timeout: 15) { title.exists && self.text(of: title) == "styled" }, "new project did not open")
        openCaptionStyle()
        XCTAssertTrue(chosen.waitForExistence(timeout: 5), "the new project did not get the saved caption style")
        shot("caption-default-applied")
    }

    // MARK: - Overlays

    func testAddTextCardOverlayAndUndo() {
        let before = overlays.count
        openTab("Titles", in: "left-panel")
        let title = app.buttons["title-preset-Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Title preset missing")
        title.click()
        XCTAssertTrue(waitFor(timeout: 10) { self.overlays.count == before + 1 }, "text card was not added")
        shot("text-card-added")
        undo()
        XCTAssertTrue(waitFor(timeout: 10) { self.overlays.count == before }, "undo did not remove the text card")
    }

    func testDeleteOverlayAndUndo() {
        let before = overlays.count
        select(overlay, "overlay")
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitFor(timeout: 10) { self.overlays.count == before - 1 }, "delete did not remove the overlay")
        shot("overlay-deleted")
        undo()
        XCTAssertTrue(waitFor(timeout: 10) { self.overlays.count == before }, "undo did not restore the overlay")
    }

    // MARK: - Keyframes

    /// Puts the playhead inside the overlay (words 6-9), selects it and adds a keyframe there.
    private func addOverlayKeyframe() {
        word(7).click()
        select(overlay, "overlay")
        addKeyframe()
    }

    private var inspectorScroll: XCUIElement { app.groups["inspector"].scrollViews.firstMatch }

    private func addKeyframe() {
        let add = app.buttons["Add keyframe"].firstMatch
        XCTAssertTrue(waitFor(timeout: 15) { add.exists && add.isEnabled }, "Add keyframe is not available")
        XCTAssertTrue(scroll(inspectorScroll, to: add), "Add keyframe is out of reach")
        add.click()
        XCTAssertTrue(app.buttons["Remove keyframe"].firstMatch.waitForExistence(timeout: 6), "keyframe was not inserted")
    }

    func testOverlaySelectShowsKeyframes() {
        addOverlayKeyframe()
        XCTAssertTrue(waitFor { self.keyframeMarkers.count == 1 }, "the timeline shows no keyframe marker")
        shot("keyframe-inserted")
        undo()
        XCTAssertTrue(waitFor { self.keyframeMarkers.count == 0 }, "undo did not remove the keyframe")
        XCTAssertTrue(app.buttons["Add keyframe"].firstMatch.exists)
    }

    func testZoomKeyframeInsertAndUndo() {
        select(clip, "video clip")
        let clear = app.buttons["Clear"].firstMatch
        XCTAssertTrue(waitFor(timeout: 15) { clear.exists }, "zoom keyframe controls missing")
        XCTAssertFalse(clear.isEnabled, "zoom starts without keyframes")
        addKeyframe()
        XCTAssertTrue(waitFor { clear.isEnabled }, "zoom keyframe was not inserted")
        XCTAssertTrue(waitFor { self.keyframeMarkers.count == 1 }, "the clip shows no keyframe marker")
        shot("zoom-keyframe")
        undo()
        XCTAssertTrue(waitFor { !clear.isEnabled }, "undo did not remove the zoom keyframe")
    }

    func testKeyframeMarkerShowsUnselectedAndDrags() {
        addOverlayKeyframe()
        select(clip, "video clip", x: 0.2)  // its middle is where the keyframe is
        XCTAssertTrue(waitFor { !self.isSelected(self.overlay) }, "overlay stayed selected")

        let marker = keyframeMarkers.firstMatch
        let toggle = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keyframes on every clip'")).firstMatch
        XCTAssertEqual(toggle.value as? String, "On")
        XCTAssertTrue(marker.exists, "an unselected overlay hides its keyframe")
        toggle.click()
        XCTAssertTrue(waitFor { toggle.value as? String == "Off" && !marker.exists }, "keyframes were not hidden")
        shot("keyframes-hidden")
        toggle.click()
        XCTAssertTrue(waitFor { toggle.value as? String == "On" && marker.exists }, "keyframes did not come back")

        let before = marker.frame.midX
        drag(marker, by: CGVector(dx: 60, dy: 0))
        XCTAssertTrue(waitFor { marker.exists && abs(marker.frame.midX - before - 60) < 8 }, "keyframe did not follow the drag")
        shot("keyframe-dragged")
        undo()
        XCTAssertTrue(waitFor { marker.exists && abs(marker.frame.midX - before) < 2 }, "undo did not move the keyframe back")
    }

    // MARK: - Timeline drags

    func testAudioTrimStartMovesGripAndUndoRestores() {
        let grip = app.descendants(matching: .any).matching(identifier: "audio-trim-in").firstMatch
        XCTAssertTrue(grip.waitForExistence(timeout: 20), "audio trim grip missing")
        let before = grip.frame.minX
        drag(grip, by: CGVector(dx: 100, dy: 0))
        XCTAssertTrue(waitFor { grip.exists && abs(grip.frame.minX - before - 100) < 20 }, "trim drag did not move the start grip")
        shot("audio-trimmed")
        undo()
        XCTAssertTrue(waitFor { grip.exists && abs(grip.frame.minX - before) < 2 }, "undo did not restore the trim")
    }

    func testMarqueeDragSelectsClipAndOverlay() {
        // From empty lane space left of the overlay, down-right across both rows.
        let start = overlay.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: -40, dy: 0))
        let end = clip.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: end)
        XCTAssertTrue(waitFor { self.isSelected(self.overlay) }, "marquee did not select the overlay")
        XCTAssertTrue(waitFor { self.isSelected(self.clip) }, "marquee did not select the clip")
        shot("marquee-selected")
    }

    func testDraggingOneSelectedItemMovesTheWholeSelection() {
        select(overlay, "overlay")
        XCUIElement.perform(withKeyModifiers: .command) {
            clip.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
        }
        XCTAssertTrue(waitFor { self.isSelected(self.overlay) && self.isSelected(self.clip) }, "⌘-click did not add the clip")
        let overlayX = overlay.frame.minX, clipX = clip.frame.minX
        drag(clip, by: CGVector(dx: 40, dy: 0))
        XCTAssertTrue(waitFor(timeout: 10) { self.clip.frame.minX > clipX + 15 }, "dragged clip did not move")
        XCTAssertTrue(waitFor { abs((self.clip.frame.minX - clipX) - (self.overlay.frame.minX - overlayX)) <= 3 },
                      "the selection did not move together")
        XCTAssertTrue(isSelected(overlay) && isSelected(clip), "the drag dropped the selection")
        shot("group-moved")
    }

    // MARK: - Agent

    /// Only opens it: a test never sends a message.
    func testAgentPanelOpensBesideTheTranscript() throws {
        app.buttons["panel-agent"].click()
        XCTAssertTrue(app.descendants(matching: .any)["agent-message"].firstMatch.waitForExistence(timeout: 5), "no message field")
        app.buttons["panel-agent"].click()
        XCTAssertTrue(app.descendants(matching: .any)["agent-message"].firstMatch.waitForNonExistence(timeout: 5), "the panel stays open")
    }

    // MARK: - Colors

    /// The base class puts the transcript back for the next test.
    func testLookAppliesToTimelineAndClipsCanBeLeftOut() {
        app.buttons["panel-colors"].click()
        let panel = app.groups["color-panel"]
        let look = panel.buttons["Clean"]
        XCTAssertTrue(look.waitForExistence(timeout: 5), "the Colors panel shows no looks")
        let tools = panel.scrollViews.firstMatch
        XCTAssertTrue(scroll(tools, to: look), "the looks are out of reach")
        look.click()
        let apply = panel.buttons["Apply to Timeline"]
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "the look was not chosen")
        XCTAssertTrue(scroll(tools, to: apply), "Apply to Timeline is out of reach")
        apply.click()
        XCTAssertTrue(panel.staticTexts["Clean is on the timeline"].waitForExistence(timeout: 5), "the look was not applied")

        let footage = panel.checkBoxes["talk.mp4"], photo = panel.checkBoxes["photo.png"]
        XCTAssertTrue(waitFor { footage.exists && self.isOn(footage) }, "the footage does not take the video grade")
        XCTAssertFalse(isOn(photo), "photos are left out unless chosen")
        shot("look-on-timeline")
        XCTAssertTrue(scroll(tools, to: footage), "Applies To is out of reach")
        footage.click()
        XCTAssertTrue(waitFor { !self.isOn(footage) }, "the footage was not left out")
        shot("footage-left-out")
        undo()
        XCTAssertTrue(waitFor { self.isOn(footage) }, "undo did not bring the footage back")
    }

    private func isOn(_ checkBox: XCUIElement) -> Bool { (checkBox.value as? NSNumber)?.boolValue ?? false }

    // MARK: - Media and export

    func testCreatePreviewProxyFinishes() {
        let gear = mediaSettings
        let notice = app.staticTexts["Preview proxies enabled. Exports use originals."]
        XCTAssertFalse(notice.exists, "proxies start off")
        gear.click()
        let create = app.menuItems["Create Preview Proxy"]
        XCTAssertTrue(create.waitForExistence(timeout: 5), "create proxy item missing")
        XCTAssertTrue(create.isEnabled, "no source is eligible for a proxy")
        create.click()
        let item = app.menuItems["talk.mp4"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "source submenu item missing")
        item.click()
        XCTAssertTrue(notice.waitForExistence(timeout: 90), "proxy generation did not finish")
        shot("proxy-created")

        toggleProxies(gear)
        XCTAssertTrue(waitFor { !notice.exists }, "proxies did not turn off")
        toggleProxies(gear)
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "proxies did not turn back on")
    }

    private func toggleProxies(_ gear: XCUIElement) {
        gear.click()
        let toggle = app.menuItems["Use Preview Proxies"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "proxy toggle missing")
        toggle.click()
    }

    func testExportWritesVideoToChosenFolder() throws {
        app.buttons["open-export"].firstMatch.click()
        let export = app.sheets.buttons["Export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 10), "export sheet did not open")
        shot("export-sheet")
        export.click()
        // Shown once the render is copied into the folder, so the file is complete.
        XCTAssertTrue(app.sheets.buttons["Reveal in Finder"].waitForExistence(timeout: 150), "export did not finish")
        shot("export-finished")
        app.sheets.buttons["Close"].click()

        let files = try FileManager.default.contentsOfDirectory(at: Self.exportFolder, includingPropertiesForKeys: nil)
        let file = try XCTUnwrap(files.first { ["mp4", "mov"].contains($0.pathExtension) }, "no video in \(Self.exportFolder.path)")
        let video = try measure(file)
        XCTAssertEqual(video.seconds, 7, accuracy: 0.2, "the export is not the length of the timeline")
        XCTAssertEqual(video.pictures, 1, "the export has no picture")
        XCTAssertGreaterThan(video.sounds, 0, "the export has no sound")
    }

    private struct Measured: Sendable { var seconds = 0.0, pictures = 0, sounds = 0 }

    /// Waits for AVFoundation's async loading, so that the test stays synchronous (see `EditorTestCase`).
    private func measure(_ file: URL) throws -> Measured {
        let loaded = expectation(description: "exported video read")
        let result = OSAllocatedUnfairLock<Result<Measured, any Error>?>(initialState: nil)
        Task.detached {
            let measured: Result<Measured, any Error>
            do {
                let asset = AVURLAsset(url: file)
                measured = .success(Measured(seconds: try await asset.load(.duration).seconds,
                                             pictures: try await asset.loadTracks(withMediaType: .video).count,
                                             sounds: try await asset.loadTracks(withMediaType: .audio).count))
            } catch { measured = .failure(error) }
            result.withLock { $0 = measured }
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 30)
        return try XCTUnwrap(result.withLock { $0 }).get()
    }
}
