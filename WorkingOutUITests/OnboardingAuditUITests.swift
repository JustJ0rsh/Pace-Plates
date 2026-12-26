import XCTest

@MainActor
final class OnboardingAuditUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    override func record(_ issue: XCTIssue) {
        attachScreenshot("Failure")
        super.record(issue)
    }
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["UITEST_MODE":"1", "UITEST_COACH_DISK":"1", "UITEST_RESET_STATE":"1", "UITEST_SHOW_ONBOARDING":"1", "UITEST_START_TAB":"home"]
        app.launchArguments = ["-ui_testing"]
        app.launch(); return app
    }
    func testSkipSetupToCompletedManualWorkoutAndReturn() {
        let app = launch(); defer { app.terminate() }
        let skip = app.buttons["Skip Setup"]
        XCTAssertTrue(skip.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["Continue"].isEnabled)
        attachScreenshot("Fresh onboarding allows skip")
        skip.tap()
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        revealBySwipingUp(start, in: app); start.tap()
        let add = app.buttons["Add Exercise"]
        revealBySwipingUp(add, in: app); add.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap(); search.typeText("Bench Press")
        let exercise = app.buttons.containing(.staticText, identifier: "Bench Press").firstMatch
        XCTAssertTrue(exercise.waitForExistence(timeout: 10), app.debugDescription)
        exercise.tap()
        let reps = app.textFields["Reps"]
        XCTAssertTrue(reps.waitForExistence(timeout: 10), app.debugDescription)
        reps.doubleTap(); reps.typeText("8")
        let enteredReps = Int(reps.value as? String ?? "") ?? 0
        XCTAssertEqual(enteredReps, 8)
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        let recorded = app.staticTexts["\(enteredReps) reps @ 0.0 lbs"]
        revealBySwipingUp(recorded, in: app)
        XCTAssertTrue(recorded.exists, app.debugDescription)
        let complete = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Set 1 complete")).firstMatch
        XCTAssertFalse(complete.exists, "Manual workout sets count when entered")
        let finish = app.buttons["workout.finish"]
        XCTAssertTrue(finish.isHittable, app.debugDescription)
        finish.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 10), "Finish must save and return to Home")
        attachScreenshot("First manual workout saved")
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launchEnvironment.removeValue(forKey: "UITEST_SHOW_ONBOARDING")
        app.launchEnvironment["UITEST_START_TAB"] = "workouts"
        app.launch()
        let session = app.staticTexts["Gym Session"]
        XCTAssertTrue(session.waitForExistence(timeout: 10), app.debugDescription)
        session.tap()
        revealBySwipingUp(recorded, in: app)
        XCTAssertTrue(recorded.exists, app.debugDescription)
        XCTAssertFalse(complete.exists, "Reopening a manual workout must preserve its original type")
        attachScreenshot("First manual history survives relaunch")
    }
    func testOptionalProfileCanRemainBlankAfterFocusChoice() {
        let app = launch(); defer { app.terminate() }
        let running = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Run better")).firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 15), app.debugDescription)
        running.tap()
        XCTAssertTrue(app.buttons["Continue"].isEnabled)
        app.buttons["Continue"].tap()
        let save = app.buttons["Save & Start"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(save.isEnabled, "Blank optional profile must not block start")
        XCTAssertTrue(app.buttons["Do This Later"].exists)
        attachScreenshot("Optional profile may stay blank")
        save.tap()
        XCTAssertTrue(app.buttons["home.quickActions.startWorkout"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        attachScreenshot("Run focus still lands on general Home")
    }
}
