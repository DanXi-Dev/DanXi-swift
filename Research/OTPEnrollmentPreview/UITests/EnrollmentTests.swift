import XCTest

final class EnrollmentTests: XCTestCase {
    func testOpenUniversityPageInsideEnrollment() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["open-otp-enrollment"].tap()
        app.buttons["在此手机绑定"].tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["close-enrollment"].waitForExistence(timeout: 5))
    }

    func testPairCancelSaveAndRemove() {
        let app = XCUIApplication()
        app.launch()
        let open = app.buttons["open-otp-enrollment"]
        let close = app.buttons["close-enrollment"]
        open.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        let remove = app.buttons["remove-local-otp"]
        func clearSaved() {
            remove.tap()
            app.buttons["确认移除"].tap()
            XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        }
        if remove.exists { clearSaved() }
        func enterFixture() {
            let input = app.secureTextFields.firstMatch
            input.tap()
            input.typeText("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
            app.buttons["生成确认口令"].tap()
            XCTAssertTrue(app.buttons["学校已确认，在本机保存"].waitForExistence(timeout: 3))
        }
        enterFixture()
        close.tap()
        open.tap()
        XCTAssertFalse(remove.exists)
        enterFixture()
        app.buttons["学校已确认，在本机保存"].tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        let savedCode = app.descendants(matching: .any)["saved-otp-code"].firstMatch
        XCTAssertTrue(savedCode.waitForExistence(timeout: 3))
        clearSaved()
        XCTAssertFalse(savedCode.exists)
        XCTAssertFalse(remove.exists)
        close.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 3))
    }
}
