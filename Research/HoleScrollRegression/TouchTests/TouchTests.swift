import XCTest
final class TouchTests: XCTestCase {
    func testJumpToBottom() {
        checkJumpToBottom()
    }

    func testJumpPastTallFirstPost() {
        checkJumpToBottom(extraArguments: ["--tall"])
    }

    private func checkJumpToBottom(extraArguments: [String] = []) {
        let app = XCUIApplication()
        app.launchArguments = ["--touch", "--jump"] + extraArguments
        app.launch()
        let jump = app.buttons["Jump"]
        XCTAssertTrue(jump.waitForExistence(timeout: 10))
        jump.tap()
        let last = app.staticTexts["floor-2000"]
        // An estimated content offset at the end can still leave a blank viewport.
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testBounce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--touch"] + (ProcessInfo.processInfo.environment["FIXTURE_VARIANT"].map { [$0] } ?? [])
        app.launch()
        sleep(6)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        for _ in 0..<8 {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            usleep(600_000)
        }
        sleep(2)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "检查 8")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "高度变化 0")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }
}
