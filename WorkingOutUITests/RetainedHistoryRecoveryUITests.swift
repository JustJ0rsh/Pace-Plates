import XCTest

@MainActor
final class RetainedHistoryRecoveryUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testReadableHistoryOpensBeforeEmptyHistoryChoiceAndKeepsNewEntries() {
        let app = XCUIApplication()
        app.launchEnvironment = ["UITEST_MODE": "1", "UITEST_RESET_STATE": "1", "UITEST_START_TAB": "home",
                                 "UITEST_FIXTURE": "recoverable_history"]
        app.launch()
        defer { app.terminate() }
        let banner = app.buttons["cloud.history.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(banner.label.contains("Recovered history"))
        XCTAssertFalse(app.buttons["storage.continueLocal"].exists)
        let log = app.buttons["Log Weight"].firstMatch
        for _ in 0..<5 {
            if log.isHittable { break }
            app.swipeUp()
        }
        log.tap()
        let field = app.textFields["Enter weight"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("87")
        app.navigationBars["Log Weight"].buttons["Save"].tap()
        let denyHealthAccess = app.buttons["UIA.Health.DoNotAllow.Button"]
        if denyHealthAccess.waitForExistence(timeout: 5) {
            denyHealthAccess.tap()
            let confirmation = app.alerts["Health Access"].buttons["OK"]
            if confirmation.waitForExistence(timeout: 4) { confirmation.tap() }
        }
        let healthWarning = app.alerts["Saved in Pace & Plates"]
        if healthWarning.waitForExistence(timeout: 10) {
            healthWarning.buttons["Done"].tap()
        }
        XCTAssertTrue(app.navigationBars["Log Weight"].waitForNonExistence(timeout: 10))
        app.tabBars.buttons["Weight"].tap()
        XCTAssertTrue(app.staticTexts["2 results"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launchEnvironment["UITEST_START_TAB"] = "workouts"
        app.launch()
        XCTAssertTrue(app.staticTexts["Recovered original workout"].waitForExistence(timeout: 20), app.debugDescription)
        app.tabBars.buttons["Weight"].tap()
        XCTAssertTrue(app.staticTexts["2 results"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["storage.continueLocal"].exists)
    }

    func testAmbiguousCopyCanBeReviewedAndRecoveredWithoutStartingOver() {
        let app = XCUIApplication()
        app.launchEnvironment = ["UITEST_MODE": "1", "UITEST_RESET_STATE": "1", "UITEST_START_TAB": "home",
                                 "UITEST_FIXTURE": "reviewable_history"]
        app.launch()
        defer { app.terminate() }
        let review = app.buttons["storage.reviewCopies"]
        XCTAssertTrue(review.waitForExistence(timeout: 20), app.debugDescription)
        review.tap()
        XCTAssertTrue(app.navigationBars["Saved History"].waitForExistence(timeout: 5))
        let copies = app.buttons.matching(identifier: "storage.recoverCopy")
        XCTAssertGreaterThanOrEqual(copies.count, 2)
        copies.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["cloud.history.banner"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["storage.continueLocal"].exists)
        app.tabBars.buttons["Workouts"].tap()
        XCTAssertTrue(app.staticTexts["Recovered original workout"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testSeparateHistoryCanAddAnOlderCopyAndReopen() {
        let app = XCUIApplication()
        app.launchEnvironment = ["UITEST_MODE": "1", "UITEST_RESET_STATE": "1", "UITEST_START_TAB": "home",
                                 "UITEST_FIXTURE": "reviewable_history"]
        app.launch()
        defer { app.terminate() }
        let proceed = app.buttons["storage.continueLocal"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 20), app.debugDescription)
        proceed.tap()
        let banner = app.buttons["cloud.history.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 20))
        XCTAssertTrue(banner.label.contains("Using new local history"))
        banner.tap()
        app.buttons["storage.reviewOtherCopies"].tap()
        let copy = app.buttons.matching(identifier: "storage.recoverCopy").firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 15))
        XCTAssertEqual(copy.label, "Add Missing Records from This Copy")
        copy.tap()
        XCTAssertTrue(app.navigationBars["Saved History"].waitForNonExistence(timeout: 30), app.debugDescription)
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launchEnvironment["UITEST_START_TAB"] = "workouts"
        app.launch()
        XCTAssertTrue(app.staticTexts["Recovered original workout"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["storage.continueLocal"].exists)
    }

}
