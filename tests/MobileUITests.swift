import XCTest

/// Run via tests/mobile_ui.py to supply the encrypted fixture on a disposable iPad.
final class MobileUITests: XCTestCase {
    @MainActor func testSharedPanelsAndReset() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "dev.yam.mobile.uitest")
        app.launch()
        let terminal = app.images["Live preview of Claude Code"]
        let browser = app.images["Live preview of Mix preview"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 15))
        XCTAssertTrue(browser.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Spaces"].exists)
        // Two wide images should stack and make use of the available width.
        let stacked = NSPredicate { _, _ in
            terminal.frame.width > app.frame.width * 0.55 && terminal.frame.maxY <= browser.frame.minY
        }
        let settled = XCTNSPredicateExpectation(predicate: stacked, object: terminal)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        XCTAssertGreaterThan(terminal.frame.width, app.frame.width * 0.55)
        XCTAssertLessThanOrEqual(terminal.frame.maxY, browser.frame.minY)

        let alert = NSPredicate(format: "label CONTAINS %@", "Check 1 of 40")
        app.buttons.matching(alert).firstMatch.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        // The collapsed banner behind the sheet has the same accessibility
        // text. Query only the scroll view containing the expanded message.
        let sheet = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.last { view in
            view.staticTexts.matching(alert).firstMatch.exists
        })
        let text = sheet.staticTexts.matching(alert).firstMatch
        XCTAssertTrue(text.label.hasSuffix("End of review"))
        XCTAssertGreaterThan(text.frame.maxY, sheet.frame.maxY)
        for _ in 0..<6 where text.frame.maxY > sheet.frame.maxY {
            sheet.swipeUp(velocity: .fast)
        }
        XCTAssertLessThanOrEqual(text.frame.maxY, sheet.frame.maxY)
        done.tap()

        // The pairing file is consumed on the first launch. The second
        // connection must come from the device keychain.
        app.terminate()
        app.launch()
        XCTAssertTrue(browser.waitForExistence(timeout: 15))
        app.buttons["Settings and help"].tap()
        app.buttons["Unpair Mac…"].tap()
        app.buttons["Unpair and Reset App"].tap()
        let welcome = app.buttons["Try Offline Demo"]
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Skip"].exists)
    }
}
