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
        // Use the persistent bell after the seven-second banner expires.
        // On slower simulators the original button can disappear mid-tap.
        let bell = app.buttons["panel.alert"].firstMatch
        XCTAssertTrue(bell.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Dismiss banner"].exists)
        bell.tap()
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
        XCTAssertTrue(app.buttons["panel.alert"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Dismiss banner"].exists)

        // The preview is beside the terminal. Send to the selected agent and
        // wait for the host's acknowledgement before testing a reconnect.
        let draft = app.textFields["Send to Claude Code"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let send = app.buttons["Send and press Return"]
        let transcript = app.textViews["terminal.transcript"]
        draft.tap()
        XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 4))
        draft.typeText("Show history")
        send.tap()
        XCTAssertTrue(transcript.waitForExistence(timeout: 12))
        let legacy = try XCTUnwrap(transcript.value as? String)
        XCTAssertTrue(legacy.contains("Claude Code v2.0.72\nWelcome back!"))
        XCTAssertTrue(legacy.contains("Recent activity\nNo recent activity"))
        XCTAssertFalse(legacy.contains("╰") || legacy.contains("│") || legacy.contains("▛"))
        XCTAssertTrue(legacy.contains("browser and has a new model. Save with Cmd+S. Change the preview in /config."))
        XCTAssertTrue(legacy.contains("\n    let y = 42\n"))
        let dividers = legacy.split(separator: "\n").filter { $0.first == "─" }
        XCTAssertEqual(dividers.count, 2)
        for line in dividers {
            XCTAssertLessThan(CGFloat(line.count) * 7.7, transcript.frame.width - 22)
        }
        let legacyShot = XCTAttachment(screenshot: app.screenshot())
        legacyShot.name = "Plain Claude output"
        legacyShot.lifetime = .keepAlways
        add(legacyShot)
        draft.tap()
        XCTAssertTrue(app.buttons["Hide keyboard"].waitForExistence(timeout: 4))
        draft.typeText("Make the beams hot pink.")
        send.tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            send.exists && !send.isEnabled && (draft.value as? String) != "Make the beams hot pink."
        }, object: send)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 10), .completed)

        // The pairing file is consumed on the first launch. The second
        // connection must come from the device keychain.
        app.terminate()
        app.launch()
        XCTAssertTrue(browser.waitForExistence(timeout: 15))
        XCTAssertTrue(transcript.waitForExistence(timeout: 15))
        let received = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (transcript.value as? String)?.contains("All checks passed") == true
        }, object: transcript)
        XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: 12), .completed)
        let lines = try XCTUnwrap(transcript.value as? String)
        XCTAssertFalse(lines.contains("\u{1b}"))
        XCTAssertFalse(lines.contains(String(repeating: "─", count: 160)))
        XCTAssertTrue(lines.contains("tests and updated"))
        XCTAssertTrue(lines.contains("Claude Code v2.0.72\nWelcome back!\n~/Orbit"))
        XCTAssertTrue(lines.contains("Recent activity\nNo recent activity"))
        XCTAssertFalse(lines.contains("▛") || lines.contains("│") || lines.contains("╰"))
        XCTAssertTrue(app.buttons["Attach photo or file"].exists)
        let rendered = XCTAttachment(screenshot: app.screenshot())
        rendered.name = "Native Claude output"
        rendered.lifetime = .keepAlways
        add(rendered)
        let moreKeys = app.buttons["terminal.keyPage"].firstMatch
        XCTAssertTrue(moreKeys.waitForExistence(timeout: 10))
        let firstPage = moreKeys.value as? String
        moreKeys.tap()
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (moreKeys.value as? String) != firstPage
        }, object: moreKeys)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 5), .completed)
        transcript.swipeDown()
        app.buttons["New panel"].tap()
        XCTAssertTrue(app.buttons["Open Terminal"].waitForExistence(timeout: 5))
        let machine = app.buttons["panelMachine"]
        XCTAssertTrue(machine.waitForExistence(timeout: 5))
        machine.tap()
        app.buttons["builder"].firstMatch.tap()
        app.buttons["Open Terminal"].tap()
        XCTAssertTrue(app.buttons["Settings and help"].waitForExistence(timeout: 5))
        app.buttons["Settings and help"].tap()
        app.buttons["Unpair Mac…"].tap()
        app.buttons["Unpair and Reset App"].tap()
        let welcome = app.buttons["Try Offline Demo"]
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        let connect = app.buttons["Connect to a Mac"]
        XCTAssertTrue(connect.exists)
        capture("Welcome", app)
        connect.tap()
        XCTAssertTrue(app.staticTexts["Pair your Mac"].waitForExistence(timeout: 5))
        capture("Pairing", app)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
