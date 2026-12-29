import Accessibility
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

    private func checkPickerAlignment(in app: XCUIApplication) {
        let close = app.buttons["exercise_picker.close"]
        let add = app.buttons["exercise_picker.add_custom"]
        let row = app.buttons.containing(.staticText, identifier: "Bodyweight Squats").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let headerCenter = (close.frame.midX + add.frame.midX) / 2
        XCTAssertEqual(headerCenter, app.frame.midX, accuracy: 2)
        XCTAssertEqual(row.frame.midX, headerCenter, accuracy: 3)
        XCTAssertEqual(row.frame.minX, close.frame.minX, accuracy: 2)
        XCTAssertEqual(row.frame.maxX, add.frame.maxX, accuracy: 2)
        XCTAssertGreaterThanOrEqual(row.frame.minY, app.buttons["exercise_picker.equipment.barbell"].frame.maxY)
        XCTAssertTrue(row.isHittable)
    }

    private func tabButton(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let bottomTab = app.tabBars.buttons[title]
        return bottomTab.exists ? bottomTab : app.buttons[title].firstMatch
    }

    private func startWorkoutAndOpenCatalog(_ app: XCUIApplication) {
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        revealBySwipingUp(start, in: app)
        start.tap()
        openCatalog(app)
    }

    private func openCatalog(_ app: XCUIApplication) {
        let add = app.buttons["workout.addExercise"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        revealBySwipingUp(add, in: app)
        add.tap()
        XCTAssertTrue(app.buttons["exercise_picker.close"].waitForExistence(timeout: 10))
    }

    private func checkBadges(_ row: XCUIElement, estimate: Int, maximum: String, unit: String) {
        XCTAssertTrue(row.staticTexts["Estimated one-rep max \(estimate) \(unit)"].waitForExistence(timeout: 8))
        XCTAssertTrue(row.staticTexts["Max weight \(maximum) \(unit)"].exists)
    }

    private func checkMotion(_ key: String, in app: XCUIApplication) {
        let demo = app.descendants(matching: .any)["exercise.preview.\(key)"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5), app.debugDescription)
        let autoPlay = !UIAccessibility.isReduceMotionEnabled && AccessibilitySettings.animatedImagesEnabled
        let control = app.buttons["exercise.preview.playback"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))

        // Sample the same visible area throughout. Re-querying a SwiftUI element for
        // every screenshot can produce a transient zero-sized frame on iPad.
        let bounds = demo.frame.insetBy(dx: 8, dy: 8)
        let screen = app.frame
        guard bounds.width > 100, bounds.height > 100, screen.contains(bounds) else {
            return XCTFail("Preview is not fully visible at \(bounds)")
        }
        func sample() -> Data? {
            guard let image = XCUIScreen.main.screenshot().image.cgImage else { return nil }
            let scale = CGFloat(image.width) / screen.width
            let region = bounds.applying(CGAffineTransform(scaleX: scale, y: scale))
            guard let cropped = image.cropping(to: region.integral) else { return nil }
            return UIImage(cgImage: cropped).pngData()
        }
        func verifyPlayback(_ playing: Bool) {
            XCTAssertEqual(control.label, playing ? "Pause animation" : "Play animation")
            guard let pixels = sample() else { return XCTFail("Could not sample the preview") }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let next = sample() else { return false }
                return pixels != next
            }, object: nil)
            changed.isInverted = !playing
            wait(for: [changed], timeout: playing ? 4 : 2)
        }

        attachScreenshot(autoPlay ? "preview-\(key)" : "still-\(key)")
        verifyPlayback(autoPlay)
        if key == "burpee" {
            control.tap()
            verifyPlayback(!autoPlay)
            control.tap()
            verifyPlayback(autoPlay)
        }
        app.navigationBars["Form Preview"].buttons["Done"].tap()
        XCTAssertTrue(demo.waitForNonExistence(timeout: 5))
    }

    func testSavedExerciseSurvivesRelaunchUntilReset() {
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let row = app.buttons.containing(.staticText, identifier: "Bodyweight Squats").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        app.buttons["Save Exercise"].tap()
        app.buttons["exercise_picker.tab.saved"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for reset in ["0", "1"] {
            app.terminate()
            app.launchEnvironment["UITEST_RESET_STATE"] = reset
            app.launch()
            startWorkoutAndOpenCatalog(app)
            app.buttons["exercise_picker.tab.saved"].tap()
            if reset == "0" {
                XCTAssertTrue(row.waitForExistence(timeout: 5))
            } else {
                XCTAssertTrue(row.waitForNonExistence(timeout: 5))
            }
        }
    }

    func testSwitchExercisePreviewSearch() {
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let field = app.searchFields["exercise_picker.search"]
        let clear = app.buttons["exercise_picker.search.clear"]
        for (query, expected) in [("abductor", "Hip Abduction"), ("adductor", "Hip Adduction")] {
            field.tap()
            field.typeText(query)
            XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 5))
            XCTAssertTrue(clear.waitForExistence(timeout: 4))
            clear.tap()
            XCTAssertTrue(clear.waitForNonExistence(timeout: 3), app.debugDescription)
        }
    }

    func testFastCustomNameUsesMatchingPreviewInWorkout() {
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let bodyweight = app.buttons["exercise_picker.equipment.bodyweight"]
        // Bodyweight starts beyond the visible chip strip on compact phones.
        app.buttons["exercise_picker.equipment.dumbbell"].swipeLeft()
        XCTAssertTrue(bodyweight.waitForExistence(timeout: 5))
        bodyweight.tap()
        app.buttons["exercise_picker.add_custom"].tap()
        let field = app.textFields["exercise_picker.custom.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        let name = "Back Flips"
        field.typeText(name)
        let preview = app.descendants(matching: .any)["exercise_picker.custom.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, name)
        XCTAssertTrue(preview.label.contains(name), preview.label)
        XCTAssertTrue(preview.label.contains("Bodyweight"), preview.label)
        attachScreenshot("custom-back-flips")
        app.buttons["exercise_picker.custom.add"].tap()
        let reps = app.textFields["Reps"]
        XCTAssertTrue(reps.waitForExistence(timeout: 10))
        reps.typeText("3")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        let action = app.buttons["Preview form for \(name)"]
        revealBySwipingUp(action, in: app)
        action.tap()
        checkMotion("backTuck", in: app)
        XCTAssertTrue(app.staticTexts[name].exists)
    }

    func testUnrecognizedCustomExerciseRemainsUsableWithoutBorrowingForm() {
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)

        let name = "Orbit Drill 47"
        app.buttons["exercise_picker.add_custom"].tap()
        let field = app.textFields["exercise_picker.custom.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(name)
        app.buttons["exercise_picker.custom.add"].tap()
        let reps = app.textFields["Reps"]
        XCTAssertTrue(reps.waitForExistence(timeout: 10))
        reps.typeText("3")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Preview form for \(name)"].exists)

        openCatalog(app)
        app.buttons["exercise_picker.tab.saved"].tap()
        let row = app.buttons.containing(.staticText, identifier: name).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Edit Exercise"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Preview Form"].exists)
        attachScreenshot("custom-no-demo")
    }

    func testPickerPlaysCompoundMovementAndKeepsSelection() {
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let search = app.searchFields["exercise_picker.search"]
        search.tap()
        let query = "burpees"
        let keyboard = app.keyboards.firstMatch
        // On iPad, typeText can switch keyboard modes while the search sheet is moving.
        if keyboard.keys["b"].waitForExistence(timeout: 3) {
            for letter in query { keyboard.keys[String(letter)].tap() }
            keyboard.buttons["Search"].tap()
        } else {
            search.typeText(query + "\n")
        }
        XCTAssertEqual(search.value as? String, query)
        let row = app.buttons.containing(.staticText, identifier: "Burpees").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1)
        let preview = app.buttons["Preview Form"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        attachScreenshot("compound-context-menu")
        preview.tap()
        checkMotion("burpee", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(row.isSelected)
        XCTAssertEqual(search.value as? String, query)
    }

    func testDumbbellTemplateAndStartedWorkoutPlayMatchingRDL() {
        let app = launchApp()
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.press(forDuration: 1)
        app.buttons["Choose Template"].tap()
        let search = app.textFields["Search templates..."]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Dumbbell Full Body\n")
        let card = app.buttons.containing(.staticText, identifier: "Beginner Dumbbell Full Body").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(card.frame.midY, search.frame.minY, "Search must leave the template accessible")
        card.tap()
        let demo = app.buttons["Preview form for Romanian Deadlift"]
        XCTAssertTrue(app.navigationBars["Template"].waitForExistence(timeout: 5))
        revealBySwipingUp(demo, in: app)
        attachScreenshot("template-exercises")
        demo.tap()
        checkMotion("dumbbellRDL", in: app)
        let begin = app.buttons.matching(NSPredicate(
            format: "label == 'Start Workout' AND identifier != 'home.quickActions.startWorkout'"
        )).firstMatch
        revealBySwipingUp(begin, in: app)
        begin.tap()
        XCTAssertTrue(app.buttons["workout.addExercise"].waitForExistence(timeout: 10), app.debugDescription)
        revealBySwipingUp(demo, in: app)
        attachScreenshot("workout-exercises")
        demo.tap()
        checkMotion("dumbbellRDL", in: app)
        XCTAssertTrue(app.staticTexts["Romanian Deadlift"].exists)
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
        let workouts = tabButton("Workouts", in: app)
        XCTAssertTrue(workouts.waitForExistence(timeout: 15))
        workouts.tap()
        let history = app.staticTexts["3 exercises • 3 sets"].firstMatch
        revealBySwipingUp(history, in: app)
        history.tap()
        openCatalog(app)
        let row = app.buttons.containing(.staticText, identifier: "Abductor").firstMatch
        checkBadges(row, estimate: 405, maximum: "320", unit: "pounds")
        app.buttons["exercise_picker.close"].tap()

        XCTAssertTrue(app.buttons["workout.addExercise"].waitForExistence(timeout: 8))
        let set = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "8 reps @ 320")).firstMatch
        revealBySwipingUp(set, in: app)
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
        revealBySwipingUp(start, in: app)
        start.tap()
        let add = app.buttons["workout.addExercise"]
        for attempt in 1...2 {
            revealBySwipingUp(add, in: app)
            add.tap()
            let row = app.buttons.containing(.staticText, identifier: "Abductor").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            attachScreenshot("picker-history-\(attempt)")
            let badge = row.staticTexts["Estimated one-rep max 405 pounds"]
            XCTAssertTrue(badge.waitForExistence(timeout: 5))
            let hint = app.otherElements["exercise_picker.save_hint"]
            XCTAssertTrue(hint.exists)
            XCTAssertEqual(hint.frame.midX, app.frame.midX, accuracy: 3)
            // On regular-width iPads the picker is presented in a centered sheet.
            XCTAssertEqual(row.frame.minX, app.buttons["exercise_picker.close"].frame.minX, accuracy: 2)
            XCTAssertEqual(row.frame.maxX, app.buttons["exercise_picker.add_custom"].frame.maxX, accuracy: 2)
            if UIDevice.current.userInterfaceIdiom == .phone {
                XCTAssertEqual(row.frame.minX, app.frame.minX + 16, accuracy: 2)
                XCTAssertEqual(row.frame.maxX, app.frame.maxX - 16, accuracy: 2)
            }
            XCTAssertGreaterThanOrEqual(app.staticTexts["Legs"].firstMatch.frame.minX, row.frame.minX)
            checkPickerAlignment(in: app)
            app.buttons["exercise_picker.close"].tap()
        }
    }

    func testPickerAlignmentAtLargeText() {
        let app = launchApp(largeText: true)
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        XCTAssertTrue(app.searchFields["exercise_picker.search"].waitForExistence(timeout: 10))
        checkPickerAlignment(in: app)
        attachScreenshot("picker-large-text")
    }

    func testLargeTextHistoryInMultiSelect() {
        let app = launchApp(largeText: true, fixture: "picker_history")
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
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
        revealBySwipingUp(start, in: app)
        start.tap()
        let add = app.buttons["workout.addExercise"]
        func pick(_ name: String) {
            revealBySwipingUp(add, in: app)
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
        revealBySwipingUp(saved, in: app)
        saved.tap()
        XCTAssertTrue(weight.waitForExistence(timeout: 5))
        XCTAssertEqual(weight.value as? String, "41.25")
        app.navigationBars["Edit Set"].buttons["Done"].tap()
        revealBySwipingUp(add, in: app)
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

    func testSearchBarCatchesTapsAroundItsText() {
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let search = app.searchFields["exercise_picker.search"]
        let toggle = app.buttons["exercise_picker.multi_select"]
        let close = app.buttons["exercise_picker.close"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertTrue(toggle.exists)

        func tap(x: CGFloat, y: CGFloat) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
        }
        // Magnifying glass, top and bottom of the glass, just above it, and its far right end.
        let bar = toggle.frame
        let spots: [(String, CGFloat, CGFloat)] = [
            ("icon", bar.maxX + 28, bar.midY),
            ("top edge", app.frame.midX, bar.minY + 3),
            ("bottom edge", app.frame.midX, bar.maxY - 3),
            ("just above", app.frame.midX, bar.minY - 4),
            ("right end", close.frame.minX + app.frame.width - 2 * close.frame.minX - 6, bar.midY)
        ]
        for (name, x, y) in spots {
            tap(x: x, y: y)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Tapping the \(name) should focus search")
            XCTAssertTrue(close.exists, "Tapping the \(name) must not pick the exercise behind it")
            search.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }

        // The gap beside the bar does nothing, rather than picking the row behind it.
        tap(x: bar.minX - 8, y: bar.midY)
        XCTAssertFalse(app.textFields["Reps"].waitForExistence(timeout: 2))
        XCTAssertTrue(close.exists)

        // The field and clear button still work, with the keyboard up.
        search.tap()
        search.typeText("leg")
        tap(x: app.frame.midX, y: toggle.frame.minY + 3)
        XCTAssertTrue(close.exists)
        search.typeText("s")
        XCTAssertEqual(search.value as? String, "legs")
        attachScreenshot("search-keyboard")
        app.buttons["exercise_picker.search.clear"].tap()
        XCTAssertNotEqual(search.value as? String, "legs")
    }

    func testTabNavigationPickerSearchCancelAndCleanNumericInputs() {
        let app = launchApp()
        defer { app.terminate() }

        XCTAssertTrue(tabButton("Home", in: app).waitForExistence(timeout: 15), app.debugDescription)
        for tabName in ["Workouts", "Coach", "Runs", "Weight", "Home"] {
            let tab = tabButton(tabName, in: app)
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing tab \(tabName)")
            tab.tap()
        }

        let startWorkout = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(startWorkout.waitForExistence(timeout: 10), app.debugDescription)
        revealBySwipingUp(startWorkout, in: app)
        startWorkout.tap()

        let addExercise = app.buttons["Add Exercise"]
        revealBySwipingUp(addExercise, in: app)
        addExercise.tap()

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

        // Clearing an empty result set must return to the first group.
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

        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Bench Press"].exists, "Canceled new set should not remain in workout")
        attachScreenshot("05-after-cancel-clean")

        revealBySwipingUp(addExercise, in: app)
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
        revealBySwipingUp(recordedSet, in: app)
        XCTAssertTrue(recordedSet.exists, app.debugDescription)

        revealBySwipingUp(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        searchField.tap()
        searchField.typeText("Bench Press")
        let est1RM = app.staticTexts["Estimated one-rep max 171 pounds"]
        XCTAssertTrue(est1RM.waitForExistence(timeout: 10), app.debugDescription)
        let maxWeight = app.staticTexts["Max weight 135 pounds"]
        XCTAssertTrue(maxWeight.waitForExistence(timeout: 5), app.debugDescription)
        attachScreenshot("06-picker-with-est-1rm")

        benchButton.tap()
        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(repsField.placeholderValue, "8", app.debugDescription)
        XCTAssertEqual(weightField.placeholderValue, "135", app.debugDescription)
        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
    }

    func testCustomExerciseCreationNeverDuplicatesBuiltInsAndDismissesCleanly() {
        let app = launchApp()
        defer { app.terminate() }

        startWorkoutAndOpenCatalog(app)
        let addExercise = app.buttons["workout.addExercise"]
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
        let frontPreview = app.descendants(matching: .any)["exercise_picker.custom.preview"].firstMatch
        XCTAssertTrue(frontPreview.waitForExistence(timeout: 5))
        XCTAssertTrue(frontPreview.label.lowercased().contains("front squat"), frontPreview.label)
        let useExisting = app.buttons["exercise_picker.custom.use_existing"]
        XCTAssertTrue(useExisting.waitForExistence(timeout: 5), "Near-duplicate banner should offer Use Existing")
        XCTAssertTrue(app.staticTexts["Front Squats (Barbell)"].exists, app.debugDescription)
        attachScreenshot("custom-01-duplicate-banner")
        app.buttons["exercise_picker.custom.add"].tap()

        let repsField = app.textFields["Reps"]
        XCTAssertTrue(repsField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(nameField.exists, "Custom exercise sheet should be dismissed")
        XCTAssertFalse(searchField.exists, "Picker should be dismissed after adding")
        XCTAssertTrue(app.staticTexts["Front Squats"].exists, "Set editor should use the built-in name")
        app.navigationBars["Edit Set"].buttons["Cancel"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)

        revealBySwipingUp(addExercise, in: app)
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

        revealBySwipingUp(addExercise, in: app)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["exercise_picker.tab.saved"].tap()
        XCTAssertTrue(app.staticTexts["My Exercises"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Zercher Carry Drill"].exists, app.debugDescription)
        attachScreenshot("custom-02-my-exercises")
        app.buttons.containing(.staticText, identifier: "Zercher Carry Drill").firstMatch.press(forDuration: 1)
        let preview = app.buttons["Preview Form"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        checkMotion("zercherCarry", in: app)
        app.buttons["exercise_picker.close"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
    }

    private func skipUnlessDemosPlay() throws {
        try XCTSkipUnless(
            !UIAccessibility.isReduceMotionEnabled && AccessibilitySettings.animatedImagesEnabled,
            "The demo stays still with these accessibility settings"
        )
    }

    /// Watches the pixels, because a finished animation looks the same as a running one to the accessibility tree.
    private func checkDemoPlaysThenRests(_ thumbnail: CGRect, _ name: String, in app: XCUIApplication) {
        func sample() -> Data? {
            guard let image = XCUIScreen.main.screenshot().image.cgImage else { return nil }
            let scale = CGFloat(image.width) / app.frame.width
            let region = thumbnail.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            return image.cropping(to: region).flatMap { UIImage(cgImage: $0).pngData() }
        }
        var last = sample(), moved = false, stillSince = Date()
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !moved || Date().timeIntervalSince(stillSince) < 3 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let next = sample()
            if next != last { moved = true; stillSince = Date(); last = next }
        }
        XCTAssertNotNil(last)
        XCTAssertTrue(moved, "\(name): the demo should play")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(stillSince), 3, "\(name): the demo should come to rest")
        attachScreenshot("demo-at-rest-\(name)")
    }

    /// A demo that never stops makes the system redraw the whole picker while nobody touches it.
    func testPickerTipDemoPlaysThenRests() throws {
        try skipUnlessDemosPlay()
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)
        let tip = app.otherElements["exercise_picker.save_hint"]
        for visit in 1...2 {
            XCTAssertTrue(tip.waitForExistence(timeout: 5), app.debugDescription)
            checkDemoPlaysThenRests(CGRect(x: tip.frame.minX + 10, y: tip.frame.midY - 20, width: 40, height: 40), "tip-\(visit)", in: app)
            app.buttons["exercise_picker.close"].tap()
            if visit == 1 { openCatalog(app) }
        }
    }

    func testExerciseFormDemosPlayThenRestAndReplayForANewPicture() throws {
        try skipUnlessDemosPlay()
        let app = launchApp()
        defer { app.terminate() }
        startWorkoutAndOpenCatalog(app)

        app.buttons["exercise_picker.add_custom"].tap()
        let field = app.textFields["exercise_picker.custom.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        let preview = app.descendants(matching: .any)["exercise_picker.custom.preview"].firstMatch
        var typed = ""
        for name in ["front squat", "bench press"] {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count) + name)
            typed = name
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            checkDemoPlaysThenRests(CGRect(x: preview.frame.minX + 10, y: preview.frame.midY - 20, width: 40, height: 40), "add-\(name)", in: app)
        }
        app.buttons["exercise_picker.custom.cancel"].tap()

        let row = app.buttons.containing(.staticText, identifier: "Bodyweight Squats").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        let edit = app.buttons["Edit Category & Equipment"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), app.debugDescription)
        edit.tap()
        let title = app.staticTexts["exercise_picker.edit.preview_name"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        // The 64-point picture sits 14 points before the name.
        checkDemoPlaysThenRests(CGRect(x: title.frame.minX - 66, y: title.frame.maxY - 20, width: 40, height: 40), "edit", in: app)
    }

    func testFullCatalogQAFiltersIntroBannerMultiSelectLongPressAndAbductorMapping() {
        let app = launchApp()
        defer { app.terminate() }

        startWorkoutAndOpenCatalog(app)
        let addExercise = app.buttons["workout.addExercise"]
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

        app.buttons["exercise_picker.close"].tap()
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
        addExercise.tap()
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(introText.waitForExistence(timeout: 2), "Intro banner must never reappear after X was pressed")
        checkPickerAlignment(in: app)
        attachScreenshot("picker-after-dismissal")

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
        searchField.typeText("abductor\n")
        let hipAbduction = app.buttons.containing(.staticText, identifier: "Hip Abduction").firstMatch
        XCTAssertTrue(hipAbduction.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Legs"].exists, "Hip Abduction must appear under Legs")
        XCTAssertFalse(app.staticTexts["Shoulders"].exists, "Hip Abduction must not appear under Shoulders")
        XCTAssertTrue(hipAbduction.label.contains("Machine"), "Hip Abduction must show Machine: \(hipAbduction.label)")
        attachScreenshot("qa-04-abductor-legs-machine")

        let clearSearch = app.buttons["exercise_picker.search.clear"]
        XCTAssertTrue(clearSearch.waitForExistence(timeout: 5), app.debugDescription)
        clearSearch.tap()
        XCTAssertTrue(clearSearch.waitForNonExistence(timeout: 3))

        searchField.tap()
        searchField.typeText("adductor\n")
        let hipAdduction = app.buttons.containing(.staticText, identifier: "Hip Adduction").firstMatch
        XCTAssertTrue(hipAdduction.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Legs"].exists, "Hip Adduction must appear under Legs")
        XCTAssertFalse(app.staticTexts["Shoulders"].exists, "Hip Adduction must not appear under Shoulders")
        XCTAssertTrue(hipAdduction.label.contains("Machine"), "Hip Adduction must show Machine: \(hipAdduction.label)")
        clearSearch.tap()
        XCTAssertTrue(clearSearch.waitForNonExistence(timeout: 3))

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

        checkPickerAlignment(in: app)
        bwSquat.tap()
        let splitSquat = app.buttons.containing(.staticText, identifier: "Bulgarian Split Squats").firstMatch
        XCTAssertTrue(splitSquat.waitForExistence(timeout: 5), app.debugDescription)
        splitSquat.tap()

        let addSelected = app.buttons["exercise_picker.add_selected"]
        XCTAssertTrue(addSelected.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(addSelected.label, "Add (2)", app.debugDescription)
        attachScreenshot("qa-07-multi-select-add-2")
        addSelected.tap()

        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Bodyweight Squats"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Bulgarian Split Squats"].waitForExistence(timeout: 5), app.debugDescription)
    }
}
