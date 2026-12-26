import XCTest

@MainActor
final class TextEntryUITests: XCTestCase {
    func testNewWorkoutTitleSelectionHandles() {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "UITEST_MODE": "1", "UITEST_RESET_STATE": "1", "UITEST_START_TAB": "home"
        ]
        app.launchArguments = ["-ui_testing"]
        app.launch()
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        let title = app.textFields["Workout Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Gym Session")
        title.tap()
        let clear = app.buttons["Clear workout title"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        // The grabbers extend past the line of text. Include that area in the field itself.
        XCTAssertGreaterThanOrEqual(title.frame.height, 48)
        attachScreenshot("Workout title selection")
        let longTitle = "Strength and conditioning with a long cooldown"
        title.typeText(longTitle)
        XCTAssertEqual(title.value as? String, longTitle)
        XCTAssertTrue(clear.isHittable)
        XCTAssertEqual(clear.frame.width, 44, accuracy: 0.001)
        XCTAssertEqual(clear.frame.height, 44, accuracy: 0.001)
        clear.tap()
        XCTAssertEqual(title.value as? String, title.placeholderValue)
    }

    func testTemplateSearchAfterSubmittingAndRefocusing() {
        let app = XCUIApplication()
        app.launchEnvironment = ["UITEST_MODE": "1", "UITEST_RESET_STATE": "1", "UITEST_START_TAB": "home"]
        app.launchArguments = ["-ui_testing"]
        app.launch()
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 5))
        start.press(forDuration: 2)
        let choose = app.buttons["Choose Template"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()
        let search = app.textFields["Search templates..."]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Strength\n")
        XCTAssertEqual(search.value as? String, "Strength")
        search.tap()
        search.typeText("Cardio")
        XCTAssertEqual(search.value as? String, "Cardio")
    }

    private func openWorkout() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "UITEST_MODE": "1",
            "UITEST_RESET_STATE": "1",
            "UITEST_START_TAB": "workouts",
            "UITEST_FIXTURE": "picker_history"
        ]
        app.launchArguments = ["-ui_testing"]
        app.launch()
        let workout = app.staticTexts["3 exercises • 3 sets"].firstMatch
        XCTAssertTrue(workout.waitForExistence(timeout: 15))
        workout.tap()
        return app
    }

    func testTitleSelectsOnFocusAndNotesPreserveExistingLines() {
        let app = openWorkout()
        defer { app.terminate() }
        let title = app.textFields["Workout Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Legs")
        title.tap()
        title.typeText("Upper")
        XCTAssertEqual(title.value as? String, "Upper")
        title.typeText(" Body")
        XCTAssertEqual(title.value as? String, "Upper Body")

        let notes = app.textViews.firstMatch
        let clearTitle = app.buttons["Clear workout title"]
        notes.tap()
        XCTAssertTrue(clearTitle.waitForNonExistence(timeout: 5))
        notes.typeText("First line\nSecond line")
        title.tap()
        XCTAssertTrue(clearTitle.waitForExistence(timeout: 5))
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        title.typeText("!")
        XCTAssertEqual(title.value as? String, "Upper Body!")
        notes.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.8)).tap()
        XCTAssertTrue(clearTitle.waitForNonExistence(timeout: 5))
        notes.typeText("!")
        XCTAssertEqual(notes.value as? String, "First line\nSecond line!")
        title.tap()
        XCTAssertTrue(clearTitle.waitForExistence(timeout: 5))
        title.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(title.value as? String, title.placeholderValue)
    }

    func testReplaceAndClearExistingSetValues() {
        let app = openWorkout()
        defer { app.terminate() }
        let set = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "8 reps @ 320")).firstMatch
        XCTAssertTrue(set.waitForExistence(timeout: 5))
        set.tap()
        let reps = app.textFields["Reps"]
        XCTAssertTrue(reps.waitForExistence(timeout: 5))
        XCTAssertEqual(reps.value as? String, "8")
        XCTAssertTrue(app.buttons["keyboard.dismiss"].waitForExistence(timeout: 5))
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        attachScreenshot("Edit Set keyboard bar")
        reps.typeText("12")
        XCTAssertEqual(reps.value as? String, "12")
        let weight = app.textFields["Weight"]
        weight.tap()
        XCTAssertFalse(app.menuItems["Cut"].exists)
        weight.typeText("95.5")
        XCTAssertEqual(weight.value as? String, "95.5")
        reps.tap()
        reps.typeText(XCUIKeyboardKey.delete.rawValue)
        reps.typeText("7")
        XCTAssertEqual(reps.value as? String, "7")
        weight.tap()
        weight.typeText("0")
        reps.tap()
        weight.tap()
        XCTAssertEqual(weight.value as? String, "0")
        let hide = app.buttons["keyboard.dismiss"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tapPastNumberPad { !hide.exists }
        XCTAssertTrue(hide.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Edit Set"].buttons["Done"].exists)
    }
}
