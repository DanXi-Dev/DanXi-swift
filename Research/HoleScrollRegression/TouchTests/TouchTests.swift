import XCTest
final class TouchTests: XCTestCase {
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
