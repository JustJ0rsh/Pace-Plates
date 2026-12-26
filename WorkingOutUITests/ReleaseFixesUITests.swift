import XCTest

@MainActor
final class ReleaseFixesUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    override func record(_ issue: XCTIssue) {
        attachScreenshot("Failure")
        super.record(issue)
    }

    func testClosingTheAppDuringAddSetKeepsOnlySavedSets() {
        let app = launch(tab: "home")
        defer { app.terminate() }
        let start = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        revealBySwipingUp(start, in: app, initialWait: 3)
        start.tap()
        let addExercise = app.buttons["workout.addExercise"]
        revealBySwipingUp(addExercise, in: app, initialWait: 3)
        addExercise.tap()
        let search = app.searchFields["exercise_picker.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Bench Press")
        let exercise = app.buttons.containing(.staticText, identifier: "Bench Press").firstMatch
        XCTAssertTrue(exercise.waitForExistence(timeout: 10))
        exercise.tap()
        let reps = app.textFields["Reps"]
        XCTAssertTrue(reps.waitForExistence(timeout: 10))
        reps.typeText("8")
        let weight = app.textFields["Weight"]
        weight.tap()
        weight.typeText("100")
        let editor = app.navigationBars["Edit Set"]
        editor.buttons["Done"].tap()

        let sets = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "8 reps @ 100"))
        let addSet = app.buttons["Add Set"]
        XCTAssertTrue(sets.firstMatch.waitForExistence(timeout: 10))
        revealBySwipingUp(addSet, in: app, initialWait: 3)
        addSet.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(reps.value as? String, "8", "Add Set still starts from the previous set")
        editor.buttons["Cancel"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10))
        XCTAssertEqual(sets.count, 1, "Cancel adds nothing")

        addSet.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        app.terminate()

        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launchEnvironment["UITEST_START_TAB"] = "workouts"
        app.launch()
        let saved = app.staticTexts["Gym Session"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        saved.tap()
        XCTAssertTrue(sets.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(sets.count, 1, "The unfinished set must not be in history")

        revealBySwipingUp(addSet, in: app, initialWait: 3)
        addSet.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.buttons["Done"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10))
        XCTAssertEqual(sets.count, 2, "Done saves the added set")
        XCTAssertTrue(app.staticTexts["Set 2"].exists)
        attachScreenshot("Second set saved")
    }

    func testAskCoachOpensImportedWorkoutAndRecordsIt() {
        let app = launch(tab: "ai")
        defer { app.terminate() }
        tap(app.buttons["coach.add_plan"], in: app)
        tap(app.buttons["coach.add_plan.paste"], in: app)
        let input = app.textViews["coach.import.paste"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText(Self.program)
        tap(app.buttons["coach.import.review"], in: app)
        XCTAssertTrue(app.navigationBars["Review Program"].waitForExistence(timeout: 10))
        tap(app.buttons["coach.plan.activate"], in: app)
        tap(app.buttons["coach.plan.open_saved"], in: app)
        XCTAssertTrue(app.navigationBars["Your Plan"].waitForExistence(timeout: 10))
        for _ in 0..<8 where !app.buttons["coach.ask"].exists {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.buttons["coach.ask"].tap()

        let open = app.buttons["ask_coach.session.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertEqual(open.label, "Open Workout")
        XCTAssertFalse(app.buttons["Start Workout"].exists)
        XCTAssertFalse(app.buttons["Complete"].exists)
        XCTAssertFalse(app.buttons["Tomorrow"].exists)
        attachScreenshot("Ask Coach with an imported plan")
        app.buttons["ask_coach.plan.open"].tap()
        XCTAssertTrue(app.navigationBars["Your Plan"].waitForExistence(timeout: 10))
        app.navigationBars["Your Plan"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let start = app.buttons["coach.session.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertEqual(start.label, "Start Workout")
        start.tap()
        XCTAssertTrue(app.buttons["Finish"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let set = app.buttons["coach.set.press.one"]
        tap(set, in: app)
        let reps = app.textFields["Reps, optional"]
        tap(reps, in: app)
        reps.typeText("8")
        let save = app.buttons["coach.set.save"]
        revealBySwipingUp(save, in: app, initialWait: 3)
        save.tapPastNumberPad { !save.exists }
        let completed = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "coach.set.press.one", "Completed: 8 reps"
        )).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 10))
        tap(app.buttons["coach.workout.finish"], in: app)
        XCTAssertTrue(app.buttons["coach.workout.finish"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        XCTAssertTrue(completed.waitForExistence(timeout: 10))
        attachScreenshot("Recorded imported workout from Ask Coach")
    }

    func testHealthSaveNoticeCanBeDismissed() {
        let app = launch(tab: "home", fixture: "health_save_failure")
        defer { app.terminate() }
        let dismiss = app.buttons["health.saveNotice.dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 15))
        attachScreenshot("Health save notice")
        let notice = app.otherElements["health.saveNotice"].firstMatch
        XCTAssertTrue(notice.exists)
        for tab in app.tabBars.buttons.allElementsBoundByIndex where tab.frame.minY > app.frame.midY {
            XCTAssertFalse(notice.frame.intersects(tab.frame), "The notice must not cover the \(tab.label) tab")
        }
        app.selectAppTab("Runs")
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5) && dismiss.isHittable, "The notice follows the user across tabs")
        attachScreenshot("Health save notice on Runs")
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
    }

    func testOnboardingMenusShowTheirTitles() {
        let app = launch(tab: "home", onboarding: true)
        defer { app.terminate() }
        let running = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Run better")).firstMatch
        XCTAssertTrue(running.waitForExistence(timeout: 15))
        running.tap()
        app.buttons["Continue"].tap()
        for title in ["Experience", "Weight goal", "Sex"] {
            let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            revealBySwipingUp(menu, in: app, initialWait: 3)
            attachScreenshot("Onboarding \(title)")
        }
        let sex = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sex")).firstMatch
        sex.tap()
        app.buttons["Female"].tap()
        XCTAssertTrue(app.staticTexts["Female"].waitForExistence(timeout: 5) || (sex.value as? String) == "Female"
                      || sex.label.contains("Female"), sex.debugDescription)
    }

    private func launch(tab: String, fixture: String? = nil, onboarding: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["UITEST_MODE": "1", "UITEST_COACH_DISK": "1", "UITEST_RESET_STATE": "1", "UITEST_START_TAB": tab]
        if let fixture { app.launchEnvironment["UITEST_FIXTURE"] = fixture }
        if onboarding { app.launchEnvironment["UITEST_SHOW_ONBOARDING"] = "1" }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        revealBySwipingUp(element, in: app, initialWait: 3)
        element.tap()
    }

    private static let program = """
    {"format":"pace-and-plates.coach-program","schemaVersion":1,"programId":"ask-coach-import","revision":1,"title":"Imported Strength","goal":"Practice an imported workout","preferredUnits":{"weight":"kg","distance":"km"},"phases":[{"id":"phase","title":"Base","overview":"Practice.","advanceMode":"scheduled"}],"sessionTemplates":[{"kind":"strength","id":"lift","title":"Imported Lift","exercises":[{"id":"press","exercise":{"key":"bench-press","name":"Bench Press","equipment":["barbell"]},"prescriptionBasis":"total","loadBasis":"totalExternal","sets":[{"id":"one","role":"working","target":{"kind":"reps","min":6,"max":10}}]}]}],"weekPatterns":[{"id":"pattern","title":"Week","slots":[{"id":"first","dayOffset":0,"sessionTemplateId":"lift"}]}],"weeks":[{"id":"week","phaseId":"phase","weekPatternId":"pattern"}]}
    """
}
