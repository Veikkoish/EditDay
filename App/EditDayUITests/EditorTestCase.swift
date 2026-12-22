import AppKit
import XCTest

/// One launch of the real app shared by every test (see scripts/ui-test.sh).
///
/// Each test starts on its own untouched copy of the fixture project, opened from the app's library, so no test
/// sees another one's edits, selection, tabs or playhead. The app is relaunched only after a failed test, which
/// may have left a sheet or menu open. Never launch the app from a test: extend this shared launch instead.
///
/// Keep `setUp`, `tearDown` and the tests synchronous: after a failure in async code XCTest cannot unwind the test,
/// and skips every test left in the class.
@MainActor
class EditorTestCase: XCTestCase {
    private static var sharedApp: XCUIApplication?
    private static var launches = 0
    private static var projectsUsed = 0
    private static var needsRelaunch = false

    enum Failure: LocalizedError {
        case outOfProjects(String)
        var errorDescription: String? {
            switch self { case .outOfProjects(let name): "no fixture project \(name): raise PROJECTS in scripts/ui-test.sh" }
        }
    }

    var app: XCUIApplication { Self.sharedApp ?? XCUIApplication() }

    static var fixture: String { ProcessInfo.processInfo.environment["EDITDAY_FIXTURE"] ?? "" }
    static var exportFolder: URL { URL(fileURLWithPath: fixture).appending(path: "exports") }

    override nonisolated func setUpWithError() throws {
        // XCTest calls this on the main thread; the class is not Sendable, so the compiler has to be told.
        nonisolated(unsafe) let test = self
        try MainActor.assumeIsolated { try test.openFreshProject() }
    }

    override nonisolated func tearDown() {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated { test.noteFailure() }
    }

    private func openFreshProject() throws {
        continueAfterFailure = false
        XCTAssertFalse(Self.fixture.isEmpty, "run scripts/ui-test.sh, which makes the fixture")
        if Self.sharedApp == nil || Self.needsRelaunch || app.state != .runningForeground {
            try launch(project: nextProject())
        } else {
            try openFromLibrary(nextProject())
        }
    }

    private func noteFailure() {
        guard let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0 else { return }
        Self.needsRelaunch = true
        guard app.state == .runningForeground, app.windows.firstMatch.exists else { return }
        // "-[EditDayUITests testName]": each failure keeps a picture of its own.
        shot("failure-" + (name.split(separator: " ").last?.dropLast() ?? "test"))
    }

    override class func tearDown() {
        MainActor.assumeIsolated {
            sharedApp?.terminate()
            sharedApp = nil
            print("EditDay UI tests: \(launches) app launch(es), \(projectsUsed) projects")
        }
        super.tearDown()
    }

    // MARK: - Launch and projects

    private func nextProject() throws -> String {
        Self.projectsUsed += 1
        let name = String(format: "case-%02d", Self.projectsUsed)
        let path = "\(Self.fixture)/projects/\(name)/project.json"
        guard FileManager.default.fileExists(atPath: path) else {
            throw Failure.outOfProjects(name)
        }
        return name
    }

    private func launch(project: String) throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES", "-didReadQuickStart", "YES",
            "-exportFolder", Self.exportFolder.path,
            // Both are remembered between launches. No panel arrangement can be read from "default", and keyframes
            // start shown in every project, whatever an earlier test chose.
            "-editorPanels", "default", "-showAllKeyframes", "YES",
            "--open-project", "\(Self.fixture)/projects/\(project)",
        ]
        app.launchEnvironment["EDITDAY_HOME"] = "\(Self.fixture)/home"
        // The first launch after a build is cold and can be very slow, so it gets a second try.
        for attempt in 1...2 {
            if app.state != .notRunning {
                app.terminate()
                _ = app.wait(for: .notRunning, timeout: 10)
            }
            app.launch()
            Self.launches += 1
            if app.windows.firstMatch.waitForExistence(timeout: 45) { break }
            XCTAssertLessThan(attempt, 2, "app window never appeared")
        }
        Self.sharedApp = app
        Self.needsRelaunch = false
        assertOpen(project, timeout: 30)
        for pane in ["left-panel", "preview-column", "inspector", "timeline"] {
            XCTAssertTrue(app.groups[pane].exists, "missing \(pane)")
        }
        XCTAssertFalse(app.groups["empty-state"].exists, "the editor shows no project")
        shot("editor")
    }

    private func openFromLibrary(_ project: String) throws {
        let row = app.buttons["project-\(project)"]
        if !row.exists { app.typeKey("0", modifierFlags: .command) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(project) is not in the library")
        let library = app.scrollViews.containing(.button, identifier: "project-\(project)").firstMatch
        XCTAssertTrue(scroll(library, to: row), "\(project) is out of reach in the library")
        row.click()
        assertOpen(project, timeout: 15)
    }

    /// The project is open, freshly loaded and nothing on its timeline is selected.
    private func assertOpen(_ project: String, timeout: TimeInterval) {
        let title = app.staticTexts["project-title"]
        XCTAssertTrue(waitFor(timeout: timeout) { title.exists && self.text(of: title) == project },
                      "\(project) did not open")
        // The open panels are the app's, not the project's: an earlier test may have put another one there.
        if !word(0).waitForExistence(timeout: 2) { app.typeKey("1", modifierFlags: .command) }
        if !mediaSettings.exists { app.typeKey("3", modifierFlags: .command) }
        XCTAssertTrue(word(0).waitForExistence(timeout: 10), "transcript words missing")
        XCTAssertTrue(mediaSettings.waitForExistence(timeout: 5), "media panel missing")
        XCTAssertTrue(overlay.waitForExistence(timeout: 10), "overlay block missing from the timeline")
        XCTAssertTrue(clip.waitForExistence(timeout: 10), "video clip missing from the timeline")
        XCTAssertFalse(isSelected(overlay) || isSelected(clip), "a fresh project starts with nothing selected")
        // Play and seek do nothing before the preview is built; until then its length reads 0:00.0.
        XCTAssertTrue(app.groups["preview-column"].staticTexts["0:00.0 / 0:07.0"].waitForExistence(timeout: 30),
                      "the preview is not ready at the start of the 7 s timeline")
    }

    // MARK: - Elements

    func word(_ index: Int) -> XCUIElement { app.staticTexts.matching(identifier: "word-\(index)").firstMatch }

    var overlays: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'overlay-'")) }
    var overlay: XCUIElement { overlays.firstMatch }
    var clip: XCUIElement { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'clip-'")).firstMatch }
    var mediaSettings: XCUIElement { app.descendants(matching: .any).matching(identifier: "media-settings").firstMatch }
    var keyframeMarkers: XCUIElementQuery { app.images.matching(identifier: "keyframe-marker") }

    func isSelected(_ element: XCUIElement) -> Bool { element.value as? String == "selected" }

    /// macOS reports a static text's string as its value, or as its label when a value is set separately.
    func text(of element: XCUIElement) -> String {
        if let value = element.value as? String, !value.isEmpty { return value }
        return element.label
    }

    // MARK: - Actions

    func undo() { app.typeKey("z", modifierFlags: .command) }
    func redo() { app.typeKey("z", modifierFlags: [.command, .shift]) }

    /// Clicks a tab inside a pane. Unscoped, "Text" is also the header button that closes the panel.
    func openTab(_ name: String, in pane: String) { app.groups[pane].buttons[name].click() }

    /// Selects a block; a click on it also proves its accessibility frame is where the block is drawn.
    /// A click on the video clip moves the playhead there, and a drag that starts on the playhead moves the playhead:
    /// pass an `x` (0…1 along the block) away from where the next drag starts.
    func select(_ element: XCUIElement, _ name: String, x: CGFloat = 0.5) {
        element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).click()
        XCTAssertTrue(waitFor { self.isSelected(element) }, "\(name) was not selected")
    }

    func drag(_ element: XCUIElement, by offset: CGVector) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(offset))
    }

    /// Scrolls up or down until the element's middle is inside the scroll view.
    func scroll(_ area: XCUIElement, to element: XCUIElement) -> Bool {
        func visible() -> Bool { area.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) }
        for _ in 0..<30 where !visible() {
            area.scroll(byDeltaX: 0, deltaY: element.frame.midY > area.frame.midY ? -60 : 60)
            _ = waitFor(timeout: 0.5, visible)
        }
        return visible()
    }

    /// Lets a click settle, so the next double-click is not counted as a triple-click.
    func waitOutDoubleClick() { Thread.sleep(forTimeInterval: NSEvent.doubleClickInterval + 0.1) }

    func waitFor(timeout: TimeInterval = 6, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return condition()
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
