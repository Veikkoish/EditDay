import XCTest

/// Drives the real app against a disposable fixture project (see scripts/ui-test.sh).
final class EditDayUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let fixture = try XCTUnwrap(env["EDITDAY_FIXTURE"], "run scripts/ui-test.sh")
        app = XCUIApplication()
        app.launchArguments = ["-didReadQuickStart", "YES", "--open-project", "\(fixture)/projects/uitest"]
        app.launchEnvironment["EDITDAY_HOME"] = "\(fixture)/home"
        // The first launch after a build is cold and can be very slow: retry up to 3 times.
        let maxLaunches = 3
        var appeared = false
        for attempt in 1...maxLaunches {
            if attempt > 1 {
                app.terminate()
                _ = app.wait(for: .notRunning, timeout: 10)
            }
            app.launch()
            appeared = app.windows.firstMatch.waitForExistence(timeout: attempt == 1 ? 30 : 45)
            if appeared { break }
        }
        XCTAssertTrue(appeared, "app window never appeared after \(maxLaunches) launches")
    }

    override func tearDown() { app?.terminate() }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String) -> XCUIElement {
        app.groups[id]
    }

    func testOpensFixtureProjectWithAllPanes() {
        for id in ["left-panel", "preview-column", "inspector", "timeline"] {
            XCTAssertTrue(element(id).waitForExistence(timeout: 20), "missing \(id)")
        }
        XCTAssertFalse(element("empty-state").exists)
        shot("editor")
    }

    func testPlayPauseToggles() {
        let play = app.buttons["play-pause"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        XCTAssertEqual(play.label, "Play")
        play.click()
        let deadline = Date().addingTimeInterval(5)
        while play.label == "Play", Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertNotEqual(play.label, "Play", "playback did not start")
        shot("playing")
    }

    private func word(_ index: Int) -> XCUIElement {
        app.staticTexts.matching(identifier: "word-\(index)").firstMatch
    }

    private func waitValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.value as? String == value { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    private func waitLabel(_ index: Int, _ label: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let el = word(index)
            if el.exists, el.label == label { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    func testCutWordsAndUndo() {
        let target = word(3)
        XCTAssertTrue(target.waitForExistence(timeout: 20), "transcript words missing")
        XCTAssertEqual(target.value as? String, "kept")
        target.click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitValue(target, "removed"), "word was not cut")
        shot("word-cut")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitValue(target, "kept"), "undo did not restore the word")
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitValue(target, "removed"), "redo did not re-cut the word")
    }

    func testTranscriptDividerDrags() {
        let divider = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Resize transcript'")).firstMatch
        XCTAssertTrue(divider.waitForExistence(timeout: 20), "divider missing")
        let media = app.buttons["Media"]
        let before = media.frame.minX
        // The split ratio persists in the app's defaults between runs, so drag whichever way has room.
        let offset: CGFloat = before < 550 ? 60 : -60
        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: offset, dy: 0)))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertGreaterThan(abs(media.frame.minX - before), 10, "divider drag did not move the divider")
        shot("divider-dragged")
    }


    func testOverlaySelectShowsKeyframes() {
        let overlay = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'")).firstMatch
        XCTAssertTrue(overlay.waitForExistence(timeout: 20), "overlay block missing from the timeline")
        XCTAssertEqual(overlay.value as? String, "not selected")
        word(7).click()  // seeks the playhead into the overlay's range (words 6-9)
        Thread.sleep(forTimeInterval: 0.5)
        overlay.click()
        let deadline = Date().addingTimeInterval(5)
        while overlay.value as? String != "selected", Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(overlay.value as? String, "selected")
        shot("overlay-selected")

        let insert = app.buttons["diamond"].firstMatch
        XCTAssertTrue(insert.waitForExistence(timeout: 15), "keyframe insert button missing")
        insert.click()
        let filled = app.staticTexts["Interpolation"].firstMatch.waitForExistence(timeout: 5)
        shot("keyframe-inserted")
        XCTAssertTrue(filled, "keyframe was not inserted")
        app.typeKey("z", modifierFlags: .command)
        let gone = NSPredicate(format: "exists == false")
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: app.staticTexts["Interpolation"].firstMatch)], timeout: 5)
        XCTAssertEqual(result, .completed, "undo did not remove the keyframe")
    }

    func testAudioTrimStartMovesGripAndUndoRestores() {
        let grip = app.descendants(matching: .any).matching(identifier: "audio-trim-in").firstMatch
        XCTAssertTrue(grip.waitForExistence(timeout: 20), "audio trim grip missing")
        let before = grip.frame.minX
        let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 100, dy: 0)))
        let moved = waitFor { grip.exists && abs(grip.frame.minX - (before + 100)) < 20 }
        shot("audio-trimmed")
        XCTAssertTrue(moved, "trim drag did not move the start grip (started at \(before))")
        app.typeKey("z", modifierFlags: .command)
        let restored = waitFor { grip.exists && abs(grip.frame.minX - before) < 20 }
        shot("audio-after-undo")
        XCTAssertTrue(restored, "undo did not restore the trim (grip exists: \(grip.exists))")
    }

    func testZoomKeyframeInsertAndUndo() {
        let clip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'clip-'")).firstMatch
        XCTAssertTrue(clip.waitForExistence(timeout: 20), "video clip missing from the timeline")
        clip.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).click()
        XCTAssertTrue(waitFor { clip.value as? String == "selected" }, "clip was not selected")
        let insert = app.buttons["diamond"].firstMatch
        let found = insert.waitForExistence(timeout: 15)
        shot("zoom-selected")
        XCTAssertTrue(found, "zoom keyframe button missing")
        let clear = app.buttons["Clear"].firstMatch
        XCTAssertFalse(clear.isEnabled, "zoom starts without keyframes")
        insert.click()
        let added = waitFor { clear.isEnabled }
        shot("zoom-keyframe")
        XCTAssertTrue(added, "zoom keyframe was not inserted")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitFor { !clear.isEnabled }, "undo did not remove the zoom keyframe")
    }

    func testExportWritesVideoToChosenFolder() throws {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["EDITDAY_FIXTURE"] ?? "/tmp").appending(path: "exports")
        try? FileManager.default.removeItem(at: out)
        app.terminate()
        app.launchArguments += ["-exportFolder", out.path]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30))
        let open = app.buttons["Export"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20), "header Export button missing")
        open.click()
        let go = app.sheets.buttons["Export"].firstMatch
        XCTAssertTrue(go.waitForExistence(timeout: 10), "export sheet did not open")
        shot("export-sheet")
        go.click()
        let done = waitFor(timeout: 150) {
            ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).contains { $0.hasSuffix(".mp4") || $0.hasSuffix(".mov") }
        }
        shot("export-finished")
        XCTAssertTrue(done, "no exported video appeared in \(out.path)")
        let size = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).compactMap {
            try? FileManager.default.attributesOfItem(atPath: out.appending(path: $0).path)[.size] as? Int
        }.max() ?? 0
        XCTAssertGreaterThan(size, 10_000, "exported file is empty")
    }

    func testPreviewProxyToggleShowsNotice() {
        if app.buttons["Media"].waitForExistence(timeout: 20) { app.buttons["Media"].click() }
        let gear = app.descendants(matching: .any).matching(identifier: "media-settings").firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 20), "media settings menu missing")
        gear.click()
        let toggle = app.menuItems["Use Preview Proxies"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "proxy toggle missing")
        toggle.click()
        let notice = app.staticTexts["Preview proxies enabled. Exports use originals."]
        let shown = notice.waitForExistence(timeout: 5)
        shot("proxies-enabled")
        XCTAssertTrue(shown, "proxy notice did not appear")
    }

    func testCaptionEditSavesAndShowsEdited() {
        let tab = app.buttons["Captions"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), "Captions tab missing")
        tab.click()
        let text = app.staticTexts.matching(identifier: "caption-text").firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), "no caption rows")
        text.doubleClick()
        let field = app.textFields["caption-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "caption editor did not open")
        field.click()
        app.typeKey(.rightArrow, modifierFlags: .command)
        app.typeText(" edited")
        shot("caption-editing")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["edited"].firstMatch.waitForExistence(timeout: 8), "caption did not save")
        shot("caption-saved")
    }

    func testWordEditInPlace() {
        let target = word(2)
        XCTAssertTrue(target.waitForExistence(timeout: 20), "transcript words missing")
        let before = target.label
        target.click()
        Thread.sleep(forTimeInterval: 1)
        target.doubleClick()
        let field = app.textFields["word-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "word editor did not open")
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("zebra")
        app.typeKey(.return, modifierFlags: [])
        shot("word-edited")
        XCTAssertTrue(waitLabel(2, "zebra"), "word not renamed (was \(before))")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitLabel(2, before), "undo did not restore the word")
    }

    func testCreatePreviewProxyFinishes() {
        if app.buttons["Media"].waitForExistence(timeout: 20) { app.buttons["Media"].click() }
        let gear = app.descendants(matching: .any).matching(identifier: "media-settings").firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 20), "media settings menu missing")
        gear.click()
        let create = app.menuItems["Create Preview Proxy"]
        XCTAssertTrue(create.waitForExistence(timeout: 5), "create proxy item missing")
        XCTAssertTrue(create.isEnabled, "no source is eligible for a proxy")
        create.click()
        let item = app.menuItems["talk.mp4"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "source submenu item missing")
        item.click()
        let notice = app.staticTexts["Preview proxies enabled. Exports use originals."]
        let done = notice.waitForExistence(timeout: 90)
        shot("proxy-created")
        XCTAssertTrue(done, "proxy generation did not finish")
    }

    func testKeyframeMarkerShowsUnselectedAndDrags() {
        let overlay = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'")).firstMatch
        XCTAssertTrue(overlay.waitForExistence(timeout: 20))
        word(7).click()
        Thread.sleep(forTimeInterval: 0.5)
        overlay.click()
        XCTAssertTrue(waitFor { overlay.value as? String == "selected" })
        let insert = app.buttons["diamond"].firstMatch
        XCTAssertTrue(insert.waitForExistence(timeout: 15))
        insert.click()
        XCTAssertTrue(app.staticTexts["Interpolation"].firstMatch.waitForExistence(timeout: 5))
        shot("kf-selected")
        // deselect by selecting the video clip instead
        let clip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'clip-'")).firstMatch
        clip.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).click()
        XCTAssertTrue(waitFor { clip.value as? String == "selected" })
        XCTAssertTrue(waitFor { overlay.value as? String == "not selected" }, "overlay stayed selected")
        
        let toggle = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keyframes on every clip'")).firstMatch
        XCTAssertTrue(toggle.exists, "keyframe visibility toggle missing")
        // The setting persists between runs: drive it to a known state each way.
        if toggle.value as? String != "Off" { toggle.click() }
        XCTAssertTrue(waitFor { toggle.value as? String == "Off" })
        shot("kf-hidden")
        toggle.click()
        XCTAssertTrue(waitFor { toggle.value as? String == "On" })
        shot("kf-visible-unselected")
        // The overlay element spans the whole lane; the fixture key sits at the playhead (~3.3 s), about 40% along it.
        let f = overlay.frame
        let origin = overlay.coordinate(withNormalizedOffset: .zero)
        let key = origin.withOffset(CGVector(dx: f.width * 0.396, dy: 7))
        key.click(forDuration: 0.1, thenDragTo: key.withOffset(CGVector(dx: 60, dy: 0)))
        Thread.sleep(forTimeInterval: 0.8)
        shot("kf-dragged")
    }

    func testAddTextCardOverlayAndUndo() {
        let overlays = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'"))
        XCTAssertTrue(overlays.firstMatch.waitForExistence(timeout: 20), "fixture overlay missing")
        let before = overlays.count
        let tab = app.buttons["Text"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Text tab missing")
        tab.click()
        let title = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Title'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Title preset missing")
        title.click()
        XCTAssertTrue(waitFor(timeout: 10) { overlays.count == before + 1 }, "text card was not added (had \(before))")
        shot("text-card-added")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitFor(timeout: 10) { overlays.count == before }, "undo did not remove the text card")
    }

    func testDeleteOverlayAndUndo() {
        let overlays = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'"))
        let overlay = overlays.firstMatch
        XCTAssertTrue(overlay.waitForExistence(timeout: 20), "fixture overlay missing")
        let before = overlays.count
        overlay.click()
        XCTAssertTrue(waitFor { overlay.value as? String == "selected" }, "overlay was not selected")
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitFor(timeout: 10) { overlays.count == before - 1 }, "delete did not remove the overlay")
        shot("overlay-deleted")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitFor(timeout: 10) { overlays.count == before }, "undo did not restore the overlay")
    }

    func testMarqueeDragSelectsClipAndOverlay() {
        let overlay = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'")).firstMatch
        let clip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'clip-'")).firstMatch
        XCTAssertTrue(overlay.waitForExistence(timeout: 20), "overlay block missing")
        XCTAssertTrue(clip.waitForExistence(timeout: 20), "video clip missing")
        XCTAssertEqual(overlay.value as? String, "not selected")
        XCTAssertNotEqual(clip.value as? String, "selected")
        // Start in empty lane space left of the overlay (it begins after 0 s), drag down-right across both rows.
        let start = overlay.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 4, dy: overlay.frame.height / 2))
        let end = clip.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: end)
        shot("marquee-selected")
        XCTAssertTrue(waitFor(timeout: 8) { overlay.value as? String == "selected" }, "marquee did not select the overlay")
        XCTAssertTrue(waitFor(timeout: 8) { clip.value as? String == "selected" }, "marquee did not select the clip")
    }

    func testDraggingOneSelectedItemMovesTheWholeSelection() {
        let overlay = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'")).firstMatch
        let clips = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'clip-'"))
        XCTAssertTrue(overlay.waitForExistence(timeout: 20), "overlay block missing")
        // The last clip has free room to its right.
        let clip = clips.element(boundBy: clips.count - 1)
        overlay.click()
        XCUIElement.perform(withKeyModifiers: .command) {
            clip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        XCTAssertTrue(waitFor { overlay.value as? String == "selected" && clip.value as? String == "selected" })
        let overlayX = overlay.frame.minX, clipX = clip.frame.minX
        let grab = clip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.click(forDuration: 0.2, thenDragTo: grab.withOffset(CGVector(dx: 40, dy: 0)))
        XCTAssertTrue(waitFor(timeout: 10) { clip.frame.minX > clipX + 15 }, "dragged clip did not move")
        XCTAssertTrue(waitFor(timeout: 10) { overlay.frame.minX > overlayX + 15 }, "the other selected item stayed behind")
        XCTAssertEqual(clip.frame.minX - clipX, overlay.frame.minX - overlayX, accuracy: 3)
        XCTAssertEqual(overlay.value as? String, "selected")
        XCTAssertEqual(clip.value as? String, "selected")
        shot("group-moved")
    }

    private func waitFor(timeout: TimeInterval = 6, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }
}
