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

    func testCustomExerciseCreationNeverDuplicatesBuiltInsAndDismissesCleanly() {
        let app = launchApp()
        defer { app.terminate() }

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 15), app.debugDescription)
        let startWorkout = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(startWorkout.waitForExistence(timeout: 10), app.debugDescription)
        reveal(startWorkout, in: app)
        startWorkout.tap()

        let addExercise = app.buttons["Add Exercise"]
        reveal(addExercise, in: app)
        addExercise.tap()

        let searchField = app.searchFields["exercise_picker.search"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)

        // 1. A near-duplicate of a built-in ("front squat" vs "Front Squats") shows the inline
        //    suggestion and Add reuses the built-in instead of creating a custom duplicate.
        let addCustom = app.buttons["exercise_picker.add_custom"]
        XCTAssertTrue(addCustom.waitForExistence(timeout: 5), app.debugDescription)
        addCustom.tap()
        let nameField = app.textFields["exercise_picker.custom.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 10), app.debugDescription)
        nameField.tap()
        nameField.typeText("front squat")
        let useExisting = app.buttons["exercise_picker.custom.use_existing"]
        XCTAssertTrue(useExisting.waitForExistence(timeout: 5), "Near-duplicate banner should offer Use Existing")
        XCTAssertTrue(app.staticTexts["Front Squats (Barbell)"].exists, app.debugDescription)
        attachScreenshot("custom-01-duplicate-banner")
        app.buttons["exercise_picker.custom.add"].tap()

        // Both the custom sheet and the picker dismiss; the set editor opens for the built-in.
        let repsField = app.textFields["Reps"]
        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(nameField.exists, "Custom exercise sheet should be dismissed")
        XCTAssertFalse(searchField.exists, "Picker should be dismissed after adding")
        XCTAssertTrue(app.staticTexts["Front Squats"].exists, "Set editor should use the built-in name")
        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)

        // 2. The catalog still has exactly one Front Squats row and no custom duplicate.
        reveal(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        searchField.tap()
        searchField.typeText("front squat")
        let frontSquatRows = app.buttons.containing(.staticText, identifier: "Front Squats")
        XCTAssertTrue(frontSquatRows.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(frontSquatRows.count, 1, "Exactly one Front Squats row should exist")
        XCTAssertFalse(app.staticTexts["front squat"].exists, "No lowercase custom duplicate should be created")
        XCTAssertFalse(app.staticTexts["Custom exercise"].exists, "The built-in must not be marked Custom")
        XCTAssertTrue(frontSquatRows.firstMatch.label.contains("Barbell"),
                      "Built-in equipment must not be overridden: \(frontSquatRows.firstMatch.label)")

        // 3. A genuinely new name creates a custom exercise and dismisses both sheets cleanly.
        addCustom.tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 10), app.debugDescription)
        nameField.tap()
        nameField.typeText("Zercher Carry Drill")
        XCTAssertFalse(app.buttons["exercise_picker.custom.use_existing"].exists, "No suggestion for a unique name")
        app.buttons["exercise_picker.custom.add"].tap()
        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(nameField.exists, "Custom exercise sheet should be dismissed")
        repsField.typeText("5")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)

        // 4. Saved shows the new exercise under My Exercises.
        reveal(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["exercise_picker.tab.saved"].tap()
        XCTAssertTrue(app.staticTexts["My Exercises"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Zercher Carry Drill"].exists, app.debugDescription)
        attachScreenshot("custom-02-my-exercises")
        app.buttons["exercise_picker.close"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testFullCatalogQAFiltersIntroBannerMultiSelectLongPressAndAbductorMapping() {
        let app = launchApp()
        defer { app.terminate() }

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 15), app.debugDescription)

        let startWorkout = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(startWorkout.waitForExistence(timeout: 10), app.debugDescription)
        reveal(startWorkout, in: app)
        startWorkout.tap()

        let addExercise = app.buttons["Add Exercise"]
        reveal(addExercise, in: app)
        addExercise.tap()

        let searchField = app.searchFields["exercise_picker.search"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)

        // 1. One-time intro banner: tapping opens guide, "Got It" keeps banner until X is tapped,
        //    and tapping X permanently dismisses it across picker re-opens.
        let introBanner = app.otherElements["exercise_picker.save_hint"]
        let introText = app.staticTexts["Press & hold any exercise"]
        XCTAssertTrue(introText.waitForExistence(timeout: 5), app.debugDescription)
        introText.tap()

        let gotIt = app.buttons["exercise_picker.intro.got_it"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 5), "Tapping intro banner should open Preview Form Instantly sheet")
        attachScreenshot("qa-01-intro-guide-sheet")
        gotIt.tap()
        XCTAssertTrue(introText.waitForExistence(timeout: 5), "Intro banner must stay visible until X is pressed")

        let dismissHint = app.buttons["exercise_picker.save_hint.dismiss"]
        XCTAssertTrue(dismissHint.waitForExistence(timeout: 5), app.debugDescription)
        dismissHint.tap()
        XCTAssertFalse(introText.waitForExistence(timeout: 2), "Tapping X should hide intro banner immediately")
        XCTAssertFalse(introBanner.exists, "Intro banner container should be removed after pressing X")

        // Close and reopen picker to confirm intro banner never comes back.
        app.buttons["exercise_picker.close"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(introText.waitForExistence(timeout: 2), "Intro banner must never reappear after X was pressed")

        // 2. Equipment filter chips + downward scroll stability.
        let barbellChip = app.buttons["exercise_picker.equipment.barbell"]
        XCTAssertTrue(barbellChip.waitForExistence(timeout: 5), app.debugDescription)
        barbellChip.tap()
        app.swipeUp()
        app.swipeUp()
        attachScreenshot("qa-02-barbell-filter-scrolled")

        // Machine sits past the right edge of the horizontal filter row on iPhone; scroll the chips left first.
        let dumbbellChip = app.buttons["exercise_picker.equipment.dumbbell"]
        XCTAssertTrue(dumbbellChip.waitForExistence(timeout: 5), app.debugDescription)
        dumbbellChip.swipeLeft()

        let machineChip = app.buttons["exercise_picker.equipment.machine"]
        XCTAssertTrue(machineChip.waitForExistence(timeout: 5), app.debugDescription)
        machineChip.tap()
        app.swipeUp()
        attachScreenshot("qa-03-machine-filter-scrolled")
        machineChip.tap() // clear filter

        // 3. Abductor & Adductor resolve under Legs / Machine (never Shoulders/Delts).
        searchField.tap()
        searchField.typeText("abductor")
        let hipAbduction = app.buttons.containing(.staticText, identifier: "Hip Abduction").firstMatch
        XCTAssertTrue(hipAbduction.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Legs"].exists, "Hip Abduction must appear under Legs")
        XCTAssertFalse(app.staticTexts["Shoulders"].exists, "Hip Abduction must not appear under Shoulders")
        XCTAssertTrue(hipAbduction.label.contains("Machine"), "Hip Abduction must show Machine: \(hipAbduction.label)")
        attachScreenshot("qa-04-abductor-legs-machine")

        let clearSearch = app.buttons["exercise_picker.search.clear"]
        XCTAssertTrue(clearSearch.waitForExistence(timeout: 5), app.debugDescription)
        clearSearch.tap()

        searchField.tap()
        searchField.typeText("adductor")
        let hipAdduction = app.buttons.containing(.staticText, identifier: "Hip Adduction").firstMatch
        XCTAssertTrue(hipAdduction.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Legs"].exists, "Hip Adduction must appear under Legs")
        XCTAssertFalse(app.staticTexts["Shoulders"].exists, "Hip Adduction must not appear under Shoulders")
        XCTAssertTrue(hipAdduction.label.contains("Machine"), "Hip Adduction must show Machine: \(hipAdduction.label)")
        clearSearch.tap()

        // Dismiss keyboard cleanly if visible.
        if app.keyboards.buttons["Search"].exists {
            app.keyboards.buttons["Search"].tap()
        }

        // 4. Long-press animated Form Preview context menu + Save Exercise + Saved tab verification.
        let bwSquat = app.buttons.containing(.staticText, identifier: "Bodyweight Squats").firstMatch
        XCTAssertTrue(bwSquat.waitForExistence(timeout: 8), app.debugDescription)
        bwSquat.press(forDuration: 1.0)
        let saveAction = app.buttons["Save Exercise"]
        XCTAssertTrue(saveAction.waitForExistence(timeout: 5), "Long-press should present context menu with Save Exercise")
        attachScreenshot("qa-05-long-press-form-preview")
        saveAction.tap()

        app.buttons["exercise_picker.tab.saved"].tap()
        XCTAssertTrue(app.staticTexts["Bodyweight Squats"].waitForExistence(timeout: 8), "Saved tab should display bookmarked exercise")
        attachScreenshot("qa-06-saved-tab-bookmarked")
        app.buttons["exercise_picker.tab.catalog"].tap()

        // 5. Center-tap multi-select toggle (must NOT activate underlying row) + Add (2) batch commit.
        let multiSelect = app.buttons["exercise_picker.multi_select"]
        XCTAssertTrue(multiSelect.waitForExistence(timeout: 5), app.debugDescription)
        multiSelect.tap()
        XCTAssertFalse(app.navigationBars["Edit Set"].exists, "Center-tapping multi-select must not open an underlying exercise row")

        XCTAssertTrue(bwSquat.waitForExistence(timeout: 5), app.debugDescription)
        bwSquat.tap()
        let splitSquat = app.buttons.containing(.staticText, identifier: "Bulgarian Split Squats").firstMatch
        XCTAssertTrue(splitSquat.waitForExistence(timeout: 5), app.debugDescription)
        splitSquat.tap()

        let addSelected = app.buttons["exercise_picker.add_selected"]
        XCTAssertTrue(addSelected.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(addSelected.label, "Add (2)", app.debugDescription)
        attachScreenshot("qa-07-multi-select-add-2")
        addSelected.tap()

        // Picker dismisses cleanly and both exercises are present in the workout session.
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Bodyweight Squats"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Bulgarian Split Squats"].waitForExistence(timeout: 5), app.debugDescription)
    }
}
