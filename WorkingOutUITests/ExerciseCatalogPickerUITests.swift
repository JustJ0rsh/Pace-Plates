import XCTest

@MainActor
final class ExerciseCatalogPickerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "UITEST_MODE": "1",
            "UITEST_COACH_DISK": "1",
            "UITEST_RESET_STATE": "1",
            "UITEST_START_TAB": "home"
        ]
        app.launchArguments = ["-ui_testing"]
        app.launch()
        return app
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "Expected element to be visible: \(app.debugDescription)")
    }

    func testTabNavigationPickerSearchCancelAndCleanNumericInputs() {
        let app = launchApp()
        defer { app.terminate() }

        // 1. Cycle through all 5 main tabs cleanly.
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 15), app.debugDescription)
        for tabName in ["Workouts", "Coach", "Runs", "Weight", "Home"] {
            let tab = tabBar.buttons[tabName]
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing tab \(tabName)")
            tab.tap()
        }

        // 2. Start a manual workout from Home quick action.
        let startWorkout = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(startWorkout.waitForExistence(timeout: 10), app.debugDescription)
        reveal(startWorkout, in: app)
        startWorkout.tap()

        let addExercise = app.buttons["Add Exercise"]
        reveal(addExercise, in: app)
        addExercise.tap()

        // 3. Verify Liquid Glass Exercise Catalog Picker opens; test equipment chip + Saved tab.
        let searchField = app.searchFields["exercise_picker.search"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        attachScreenshot("01-picker-catalog")

        let barbellChip = app.buttons["exercise_picker.equipment.barbell"]
        XCTAssertTrue(barbellChip.waitForExistence(timeout: 5), app.debugDescription)
        barbellChip.tap()
        barbellChip.tap() // toggle off

        let savedTab = app.buttons["exercise_picker.tab.saved"]
        let catalogTab = app.buttons["exercise_picker.tab.catalog"]
        savedTab.tap()
        catalogTab.tap()

        // 4. Scroll down first, then search "Bench Press" to verify scroll resets and results aren't blank.
        app.swipeUp()
        app.swipeUp()
        searchField.tap()
        searchField.typeText("Bench Press")
        let benchButton = app.buttons.containing(.staticText, identifier: "Bench Press").firstMatch
        XCTAssertTrue(benchButton.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(benchButton.isHittable, "Bench Press should be visible and hittable after post-scroll search")
        attachScreenshot("02-picker-search-after-scroll")

        // 5. Open Edit Set: verify Reps and Weight focus cleanly without Cut/Copy/AutoFill popup.
        benchButton.tap()
        let repsField = app.textFields["Reps"]
        let weightField = app.textFields["Weight"]
        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.menuItems["Cut"].exists, "Edit menu should not pop up on initial Reps focus")
        XCTAssertFalse(app.menuItems["Copy"].exists, "Edit menu should not pop up on initial Reps focus")
        attachScreenshot("03-edit-set-reps-focused")

        weightField.tap()
        XCTAssertFalse(app.menuItems["Cut"].exists, "Edit menu should not pop up when tapping Weight")
        XCTAssertFalse(app.menuItems["Copy"].exists, "Edit menu should not pop up when tapping Weight")
        attachScreenshot("04-edit-set-weight-focused")

        // 6. Cancel new set: verify zero-rep placeholder is removed cleanly.
        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Bench Press"].exists, "Canceled new set should not remain in workout")
        attachScreenshot("05-after-cancel-clean")

        // 7. Re-add Bench Press, type 8 reps @ 135 lbs cleanly without doubleTap/selectAll workarounds.
        reveal(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        searchField.tap()
        searchField.typeText("Bench Press")
        XCTAssertTrue(benchButton.waitForExistence(timeout: 10), app.debugDescription)
        benchButton.tap()

        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        repsField.typeText("8")
        weightField.tap()
        weightField.typeText("135")
        XCTAssertFalse(app.menuItems["Cut"].exists, "Edit menu should not appear while entering Weight")
        app.navigationBars["Edit Set"].buttons["Done"].tap()

        let recordedSet = app.staticTexts["8 reps @ 135.0 lbs"]
        reveal(recordedSet, in: app)
        XCTAssertTrue(recordedSet.exists, app.debugDescription)

        // 8. Re-open picker to verify Est. 1RM badge renders for the logged Bench Press set.
        reveal(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        searchField.tap()
        searchField.typeText("Bench Press")
        let est1RM = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Est. 1RM")).firstMatch
        XCTAssertTrue(est1RM.waitForExistence(timeout: 10), app.debugDescription)
        attachScreenshot("06-picker-with-est-1rm")
    }
}
