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
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 20) {
            // Rare slow first launch: relaunch once before failing.
            app.terminate()
            app.launch()
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30), "app window never appeared")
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
        XCTAssertTrue(insert.waitForExistence(timeout: 5), "keyframe insert button missing")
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
        let found = insert.waitForExistence(timeout: 5)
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

    private func waitFor(timeout: TimeInterval = 6, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }
}
