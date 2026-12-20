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
}
