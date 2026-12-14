import XCTest

@MainActor
final class ExerciseCatalogPickerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchApp(largeText: Bool = false, fixture: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "UITEST_MODE": "1",
            "UITEST_COACH_DISK": "1",
            "UITEST_RESET_STATE": "1",
            "UITEST_START_TAB": "home"
        ]
        app.launchEnvironment["UITEST_FIXTURE"] = fixture
        app.launchArguments = ["-ui_testing"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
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

    private func checkPickerAlignment(in app: XCUIApplication) {
        let close = app.buttons["exercise_picker.close"]
        let add = app.buttons["exercise_picker.add_custom"]
        let row = app.buttons.containing(.staticText, identifier: "Bodyweight Squats").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let headerCenter = (close.frame.midX + add.frame.midX) / 2
        XCTAssertEqual(headerCenter, app.frame.midX, accuracy: 2)
        XCTAssertEqual(row.frame.midX, headerCenter, accuracy: 3)
        XCTAssertGreaterThanOrEqual(row.frame.minY, app.buttons["exercise_picker.equipment.barbell"].frame.maxY)
        XCTAssertTrue(row.isHittable)
    }

    private func startWorkoutAndOpenCatalog(_ app: XCUIApplication) {
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        reveal(start, in: app)
        start.tap()
        openCatalog(app)
    }

    private func openCatalog(_ app: XCUIApplication) {
        let add = app.buttons["workout.addExercise"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        reveal(add, in: app)
        add.tap()
        XCTAssertTrue(app.buttons["exercise_picker.close"].waitForExistence(timeout: 10))
    }

    private func checkBadges(_ row: XCUIElement, estimate: Int, maximum: String, unit: String) {
        XCTAssertTrue(row.staticTexts["Estimated one-rep max \(estimate) \(unit)"].waitForExistence(timeout: 8))
        XCTAssertTrue(row.staticTexts["Max weight \(maximum) \(unit)"].exists)
    }

    func testRapidExerciseChangesPreserveHistoryAndMetricBadges() {
        let app = launchApp(fixture: "picker_history")
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let abductor = app.buttons.containing(.staticText, identifier: "Abductor").firstMatch
        let adductor = app.buttons.containing(.staticText, identifier: "Adductor").firstMatch
        checkBadges(abductor, estimate: 405, maximum: "320", unit: "pounds")
        checkBadges(adductor, estimate: 424, maximum: "335", unit: "pounds")
        app.buttons["exercise_picker.multi_select"].tap()
        for row in [abductor, adductor, abductor, adductor, abductor, adductor, abductor] { row.tap() }
        XCTAssertFalse(abductor.isSelected)
        XCTAssertTrue(adductor.isSelected)
        checkBadges(abductor, estimate: 405, maximum: "320", unit: "pounds")
        checkBadges(adductor, estimate: 424, maximum: "335", unit: "pounds")
        attachScreenshot("picker-alternating-pounds")
        app.buttons["exercise_picker.close"].tap()
        app.buttons["workout.finish"].tap()

        let settings = app.buttons["home.settings.button"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let metric = app.segmentedControls.buttons["Metric"]
        XCTAssertTrue(metric.waitForExistence(timeout: 8))
        metric.tap()
        XCTAssertTrue(metric.isSelected)
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        startWorkoutAndOpenCatalog(app)
        for (row, weight, estimate) in [(abductor, 320.0, 184), (adductor, 335.0, 192)] {
            let kg = Measurement(value: weight, unit: UnitMass.pounds).converted(to: .kilograms).value
            let amount = kg.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
            checkBadges(row, estimate: estimate, maximum: amount, unit: "kilograms")
            XCTAssertFalse(row.label.contains("pounds"))
        }
        attachScreenshot("picker-kilograms")
    }

    func testSameCountEditRefreshesReopenedPicker() {
        let app = launchApp(fixture: "picker_history")
        defer { app.terminate() }
        let workouts = app.tabBars.buttons["Workouts"]
        XCTAssertTrue(workouts.waitForExistence(timeout: 15))
        workouts.tap()
        let history = app.staticTexts["3 exercises • 3 sets"].firstMatch
        reveal(history, in: app)
        history.tap()
        openCatalog(app)
        let row = app.buttons.containing(.staticText, identifier: "Abductor").firstMatch
        checkBadges(row, estimate: 405, maximum: "320", unit: "pounds")
        app.buttons["exercise_picker.close"].tap()

        XCTAssertTrue(app.buttons["workout.addExercise"].waitForExistence(timeout: 8))
        let set = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "8 reps @ 320")).firstMatch
        reveal(set, in: app)
        set.tap()
        let reps = app.textFields["Reps"]
        XCTAssertTrue(reps.waitForExistence(timeout: 8))
        XCTAssertEqual(reps.value as? String, "8")
        reps.typeText(XCUIKeyboardKey.delete.rawValue + "6")
        XCTAssertEqual(reps.value as? String, "6")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        let edited = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "6 reps @ 320")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 8))
        XCTAssertFalse(set.exists)
        openCatalog(app)
        checkBadges(row, estimate: 384, maximum: "320", unit: "pounds")
        XCTAssertFalse(row.label.contains("405 pounds"))
        attachScreenshot("picker-same-count-edit")
        app.buttons["exercise_picker.close"].tap()
        app.buttons["workout.finish"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 8))
    }

    func testPickerAlignmentWithCustomExercisesAndHistory() {
        let app = launchApp(fixture: "picker_history")
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        reveal(start, in: app)
        start.tap()
        let add = app.buttons["workout.addExercise"]
        for attempt in 1...2 {
            reveal(add, in: app)
            add.tap()
            let row = app.buttons.containing(.staticText, identifier: "Abductor").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            attachScreenshot("picker-history-\(attempt)")
            let badge = row.staticTexts["Estimated one-rep max 405 pounds"]
            XCTAssertTrue(badge.waitForExistence(timeout: 5))
            let hint = app.otherElements["exercise_picker.save_hint"]
            XCTAssertTrue(hint.exists)
            XCTAssertEqual(hint.frame.midX, app.frame.midX, accuracy: 3)
            XCTAssertEqual(row.frame.minX, app.frame.minX + 16, accuracy: 2)
            XCTAssertEqual(row.frame.maxX, app.frame.maxX - 16, accuracy: 2)
            XCTAssertGreaterThanOrEqual(app.staticTexts["Legs"].firstMatch.frame.minX, row.frame.minX)
            checkPickerAlignment(in: app)
            app.buttons["exercise_picker.close"].tap()
        }
    }

    func testPickerAlignmentAtLargeText() {
        let app = launchApp(largeText: true)
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        reveal(start, in: app)
        start.tap()
        let add = app.buttons["workout.addExercise"]
        reveal(add, in: app)
        add.tap()
        XCTAssertTrue(app.searchFields["exercise_picker.search"].waitForExistence(timeout: 10))
        checkPickerAlignment(in: app)
        attachScreenshot("picker-large-text")
    }

    func testLargeTextHistoryInMultiSelect() {
        let app = launchApp(largeText: true, fixture: "picker_history")
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        reveal(start, in: app)
        start.tap()
        let add = app.buttons["workout.addExercise"]
        reveal(add, in: app)
        add.tap()
        let multi = app.buttons["exercise_picker.multi_select"]
        XCTAssertTrue(multi.waitForExistence(timeout: 10))
        multi.tap()
        let row = app.buttons.containing(.staticText, identifier: "Abductor").firstMatch
        let maxWeight = row.staticTexts["Max weight 320 pounds"]
        XCTAssertTrue(maxWeight.waitForExistence(timeout: 8))
        row.swipeUp()
        XCTAssertEqual(row.frame.midX, app.frame.midX, accuracy: 3)
        for label in ["Estimated one-rep max 405 pounds", "Max weight 320 pounds"] {
            let badge = row.staticTexts[label]
            XCTAssertTrue(badge.exists)
            XCTAssertGreaterThanOrEqual(badge.frame.minX, row.frame.minX)
            XCTAssertLessThanOrEqual(badge.frame.maxX, row.frame.maxX)
        }
        attachScreenshot("picker-large-text-history")
    }

    func testDecimalWeightAndDistanceOnlyCardio() {
        let app = launchApp()
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        reveal(start, in: app)
        start.tap()
        let add = app.buttons["workout.addExercise"]
        func pick(_ name: String) {
            reveal(add, in: app)
            add.tap()
            let search = app.searchFields["exercise_picker.search"]
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            search.tap()
            search.typeText(name)
            let result = app.buttons.containing(.staticText, identifier: name).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 5))
            result.tap()
            XCTAssertTrue(app.navigationBars["Edit Set"].waitForExistence(timeout: 10))
        }
        pick("Bench Press")
        let weight = app.textFields["Weight"]
        app.textFields["Reps"].typeText("8")
        weight.tap()
        weight.typeText("41,25")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        let amount = 41.25.formatted(.number.grouping(.never).precision(.fractionLength(1...3)))
        let saved = app.buttons.containing(.staticText, identifier: "8 reps @ \(amount) lbs").firstMatch
        reveal(saved, in: app)
        saved.tap()
        XCTAssertTrue(weight.waitForExistence(timeout: 5))
        XCTAssertEqual(weight.value as? String, "41.25")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        reveal(add, in: app)
        add.tap()
        let search = app.searchFields["exercise_picker.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Bench Press")
        let bench = app.buttons.containing(.staticText, identifier: "Bench Press").firstMatch
        XCTAssertTrue(bench.staticTexts["Max weight \(amount) pounds"].waitForExistence(timeout: 8))
        bench.tap()
        XCTAssertTrue(weight.waitForExistence(timeout: 5))
        XCTAssertEqual(weight.placeholderValue, amount)
        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
        pick("Running")
        let distance = app.textFields["0.00"]
        XCTAssertTrue(distance.waitForExistence(timeout: 5))
        distance.tap()
        distance.typeText("0")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Running"].exists)
        pick("Running")
        XCTAssertTrue(distance.waitForExistence(timeout: 5))
        distance.tap()
        distance.typeText("3.1")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "3.10 mi")).firstMatch.waitForExistence(timeout: 5))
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
        checkPickerAlignment(in: app)
        attachScreenshot("01-picker-catalog")

        let barbellChip = app.buttons["exercise_picker.equipment.barbell"]
        XCTAssertTrue(barbellChip.waitForExistence(timeout: 5), app.debugDescription)
        barbellChip.tap()
        barbellChip.tap() // toggle off

        let savedTab = app.buttons["exercise_picker.tab.saved"]
        let catalogTab = app.buttons["exercise_picker.tab.catalog"]
        savedTab.tap()
        catalogTab.tap()

        // Search can remove the scroll view entirely. Clearing it must return to the first group.
        app.swipeUp()
        app.swipeUp()
        searchField.tap()
        searchField.typeText("zzznotanexercise")
        XCTAssertTrue(app.staticTexts["No Matching Exercises"].waitForExistence(timeout: 5))
        app.buttons["exercise_picker.search.clear"].tap()
        checkPickerAlignment(in: app)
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

        // 8. Re-open picker to verify Est. 1RM and Max weight badges render for the logged Bench Press set.
        reveal(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        searchField.tap()
        searchField.typeText("Bench Press")
        let est1RM = app.staticTexts["Estimated one-rep max 171 pounds"]
        XCTAssertTrue(est1RM.waitForExistence(timeout: 10), app.debugDescription)
        let maxWeight = app.staticTexts["Max weight 135 pounds"]
        XCTAssertTrue(maxWeight.waitForExistence(timeout: 5), app.debugDescription)
        attachScreenshot("06-picker-with-est-1rm")

        // 9. Select Bench Press again and verify Edit Set shows the previous reps & weight as placeholders.
        benchButton.tap()
        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(repsField.placeholderValue, "8", app.debugDescription)
        XCTAssertEqual(weightField.placeholderValue, "135", app.debugDescription)
        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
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
        checkPickerAlignment(in: app)
        attachScreenshot("picker-after-dismissal")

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
