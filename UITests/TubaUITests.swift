import XCTest

final class TubaUITests: XCTestCase {
    @MainActor func testLaunchAndSave() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let save = app.buttons["save-fixture"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        save.tap()
        XCTAssertTrue(app.buttons["saved-fixture"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testNativeMovie() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture"]
        app.launch()
        let video = app.buttons["Play The art of sound"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout:15))
        video.tap()
        let minimize = app.buttons["Minimize"].firstMatch
        XCTAssertTrue(minimize.waitForExistence(timeout:10))
        XCTAssertTrue(app.navigationBars["Local movie"].waitForExistence(timeout:15))
        minimize.tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout:10))
        pause.tap()
        let resume = app.buttons["Play"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout:5))
        resume.tap()
        XCTAssertTrue(pause.waitForExistence(timeout:5))
        app.buttons["Close player"].firstMatch.tap()
        XCTAssertTrue(pause.waitForNonExistence(timeout:5))
        // Replacing a playing item must not reuse its old status observation.
        XCTAssertTrue(video.waitForExistence(timeout:5))
        video.tap()
        XCTAssertTrue(app.navigationBars["Local movie"].waitForExistence(timeout:15))
        minimize.tap()
        XCTAssertTrue(pause.waitForExistence(timeout:10))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor func testOpeningPublicVideo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture", "-public-video"]
        app.launch()
        let video = app.buttons["Play Me at the zoo"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 15))
        video.tap()
        let minimize = app.buttons["Minimize"].firstMatch
        XCTAssertTrue(minimize.waitForExistence(timeout: 10))
        // Exercise artwork delivery, late metadata and any unavailable-stream UI.
        let exited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "state == %d", XCUIApplication.State.notRunning.rawValue), object: app)
        XCTAssertEqual(XCTWaiter.wait(for:[exited],timeout:7), .timedOut)
        XCTAssertEqual(app.state, .runningForeground)
        minimize.tap()
        XCTAssertTrue(app.buttons["Close player"].firstMatch.waitForExistence(timeout:5))
    }
}
