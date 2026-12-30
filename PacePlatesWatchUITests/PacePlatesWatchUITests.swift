import XCTest

final class PacePlatesWatchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchCleanApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("--watch-uitest-reset")
        app.launch()
        return app
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func scrollToElement(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 6) -> Bool {
        if element.exists && element.isHittable { return true }
        for _ in 0..<maxSwipes {
            app.swipeUp()
            if element.exists && element.isHittable { return true }
        }
        return element.exists
    }

    func testFullWatchWorkoutAndSetLoggingFlow() {
        let app = launchCleanApp()

        let newWorkout = app.buttons["watch.newWorkout"]
        XCTAssertTrue(newWorkout.waitForExistence(timeout: 15), "New Workout button should appear on Home")
        attachScreenshot(app, name: "01_Watch_Home")

        // 1. Start Quick Workout
        newWorkout.tap()
        let addExercise = app.buttons["watch.addExercise"]
        XCTAssertTrue(addExercise.waitForExistence(timeout: 10), "Active Workout should show Add Exercise")

        // 2. Pick Chest -> Bench Press
        addExercise.tap()
        let chestButton = app.buttons["watch.muscleGroup.Chest"]
        XCTAssertTrue(scrollToElement(chestButton, in: app), "Chest muscle group should exist")
        chestButton.tap()

        let benchButton = app.buttons["watch.pick.Bench Press"]
        XCTAssertTrue(benchButton.waitForExistence(timeout: 8), "Bench Press should appear under Chest")
        benchButton.tap()

        // 3. Verify Set 1 and Add Set scrolling for multiple sets (Sets 1..4)
        let addSet = app.buttons["watch.addSet"]
        XCTAssertTrue(addSet.waitForExistence(timeout: 8), "Add Set button should appear")
        XCTAssertTrue(app.buttons["watch.set.1.edit"].waitForExistence(timeout: 5), "Set 1 should be logged automatically")

        addSet.tap()
        XCTAssertTrue(app.buttons["watch.set.2.edit"].waitForExistence(timeout: 5), "Set 2 should appear")
        addSet.tap()
        XCTAssertTrue(app.buttons["watch.set.3.edit"].waitForExistence(timeout: 5), "Set 3 should appear")
        addSet.tap()
        let set4Edit = app.buttons["watch.set.4.edit"]
        XCTAssertTrue(set4Edit.waitForExistence(timeout: 5), "Set 4 should appear and scroll into view")
        attachScreenshot(app, name: "03_Watch_ExerciseSets")

        // 4. Open Set Editor on Set 4, adjust weight & reps, switch unit round-trip
        set4Edit.tap()
        let weightPlus = app.buttons["watch.editor.weight.plus"]
        XCTAssertTrue(weightPlus.waitForExistence(timeout: 8), "Weight + button should appear in Set Editor")
        attachScreenshot(app, name: "04_Watch_SetEditor")
        weightPlus.tap()

        let repsPlus = app.buttons["watch.editor.reps.plus"]
        XCTAssertTrue(repsPlus.waitForExistence(timeout: 5), "Reps + button should appear in Set Editor")
        repsPlus.tap()

        let stepButton = app.buttons["watch.editor.step"]
        if scrollToElement(stepButton, in: app, maxSwipes: 3) {
            stepButton.tap()
        }
        let unitButton = app.buttons["watch.editor.unit"]
        XCTAssertTrue(scrollToElement(unitButton, in: app))
        unitButton.tap()
        XCTAssertTrue(unitButton.label.contains("kg"))
        unitButton.tap()
        XCTAssertTrue(unitButton.label.contains("lbs"))

        let doneButton = app.buttons["watch.editor.done"]
        XCTAssertTrue(scrollToElement(doneButton, in: app, maxSwipes: 4), "Done button should exist in Set Editor")
        doneButton.tap()

        // 5. Verify Rest Timer opens cleanly and closes via its close button
        let restButton = app.buttons["watch.restTimer"]
        XCTAssertTrue(restButton.waitForExistence(timeout: 8), "Rest timer button should exist")
        restButton.tap()
        XCTAssertTrue(app.buttons["watch.rest.60"].waitForExistence(timeout: 5), "60s rest preset should exist")
        attachScreenshot(app, name: "rest-presets")
        let sheetClose = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(sheetClose.waitForExistence(timeout: 5), "Rest sheet close button should exist")
        sheetClose.tap()

        // 6. Back to Active Workout and Finish Workout
        XCTAssertTrue(addSet.waitForExistence(timeout: 5), "Should return to Exercise Sets after closing Rest sheet")
        let backButton = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5), "Back button should exist on Exercise Sets")
        backButton.tap()

        let benchRow = app.buttons["watch.exercise.Bench Press"]
        XCTAssertTrue(scrollToElement(benchRow, in: app, maxSwipes: 4), "Bench Press should appear in Active Workout")
        attachScreenshot(app, name: "02_Watch_ActiveWorkout")

        let finishButton = app.buttons["watch.finishWorkout"]
        XCTAssertTrue(scrollToElement(finishButton, in: app, maxSwipes: 4), "Finish Workout button should appear")
        finishButton.tap()

        let saveAndPush = app.buttons["watch.saveAndPush"]
        XCTAssertTrue(scrollToElement(saveAndPush, in: app, maxSwipes: 4), "Save & Push button should appear on Finish sheet")
        attachScreenshot(app, name: "05_Watch_FinishWorkout")
        saveAndPush.tap()

        // 7. Verify returned to Home and History shows saved workout
        XCTAssertTrue(newWorkout.waitForExistence(timeout: 10), "Should return to Home after saving workout")
        let historyButton = app.buttons["watch.history"]
        XCTAssertTrue(scrollToElement(historyButton, in: app, maxSwipes: 5), "History link should appear on Home")
        historyButton.tap()
        XCTAssertTrue(app.buttons["watch.pushNow"].waitForExistence(timeout: 5), "Pending workout should show Push to iPhone in History")
        attachScreenshot(app, name: "history")
    }

    func testResumeDraftAndPendingHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["--watch-uitest-reset", "--watch-uitest-draft"]
        app.launch()
        let resume = app.buttons["watch.resumeWorkout"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        resume.tap()
        let bench = app.buttons["watch.exercise.Bench Press"]
        XCTAssertTrue(bench.waitForExistence(timeout: 8))
        attachScreenshot(app, name: "store-02-active")
        bench.tap()
        let edit = app.buttons["watch.set.2.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        attachScreenshot(app, name: "store-03-sets")
        edit.tap()
        let plus = app.buttons["watch.editor.reps.plus"]
        XCTAssertTrue(plus.waitForExistence(timeout: 8))
        attachScreenshot(app, name: "store-04-editor")
        plus.tap()
        attachScreenshot(app, name: "reps-selected")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        app.terminate()
        app.launchArguments = ["--watch-uitest-rest"]
        app.launch()
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        resume.tap()
        XCTAssertTrue(bench.waitForExistence(timeout: 8))
        bench.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(edit.label.contains("145") && edit.label.contains("9"), edit.label)
        attachScreenshot(app, name: "sets-rest")
        app.buttons["watch.restTimer"].tap()
        let stop = app.buttons["watch.rest.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        attachScreenshot(app, name: "rest-running")
        stop.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        let finish = app.buttons["watch.finishWorkout"]
        XCTAssertTrue(scrollToElement(finish, in: app))
        finish.tap()
        let save = app.buttons["watch.saveAndPush"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        attachScreenshot(app, name: "store-05-finish")
        save.tap()
        XCTAssertTrue(app.buttons["watch.newWorkout"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["watch.newWorkout"].waitForExistence(timeout: 15))
        XCTAssertFalse(resume.exists)
        let history = app.buttons["watch.history"]
        XCTAssertTrue(scrollToElement(history, in: app))
        history.tap()
        XCTAssertTrue(app.buttons["watch.pushNow"].waitForExistence(timeout: 8))
        attachScreenshot(app, name: "store-06-history")
    }

    func testDiscardDraftSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--watch-uitest-reset", "--watch-uitest-draft"]
        app.launch()
        let resume = app.buttons["watch.resumeWorkout"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        resume.tap()
        let discard = app.buttons["watch.discardWorkout"]
        XCTAssertTrue(scrollToElement(discard, in: app))
        discard.tap()
        let confirm = app.buttons["Discard Workout"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["watch.newWorkout"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["watch.newWorkout"].waitForExistence(timeout: 15))
        XCTAssertFalse(resume.exists)
    }

    func testDeletePendingWorkoutSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--watch-uitest-reset", "--watch-uitest-draft"]
        app.launch()
        let resume = app.buttons["watch.resumeWorkout"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        resume.tap()
        let finish = app.buttons["watch.finishWorkout"]
        XCTAssertTrue(scrollToElement(finish, in: app))
        finish.tap()
        let save = app.buttons["watch.saveAndPush"]
        XCTAssertTrue(scrollToElement(save, in: app))
        save.tap()
        XCTAssertTrue(app.buttons["watch.newWorkout"].waitForExistence(timeout: 10))
        let history = app.buttons["watch.history"]
        XCTAssertTrue(scrollToElement(history, in: app))
        history.tap()
        let workout = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Upper Body")).firstMatch
        XCTAssertTrue(scrollToElement(workout, in: app))
        workout.tap()
        let delete = app.buttons["watch.deleteWorkout"]
        XCTAssertTrue(scrollToElement(delete, in: app))
        delete.tap()
        let confirm = app.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let empty = app.staticTexts["Finished workouts appear here."]
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["watch.newWorkout"].waitForExistence(timeout: 15))
        XCTAssertTrue(scrollToElement(history, in: app))
        history.tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["watch.pushNow"].exists)
    }

    func testUserTemplatePrefersExplicitMetricWeightOverRecents() {
        let app = XCUIApplication()
        app.launchArguments = ["--watch-uitest-reset", "--watch-uitest-template"]
        app.launch()
        let template = app.buttons["watch.template.Upper Body Strength Day"]
        XCTAssertTrue(template.waitForExistence(timeout: 15))
        attachScreenshot(app, name: "store-01-home")
        template.tap()
        let bench = app.buttons["watch.exercise.Bench Press"]
        XCTAssertTrue(bench.waitForExistence(timeout: 8))
        bench.tap()
        let first = app.buttons["watch.set.1.edit"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(first.label.contains("135 lbs"), first.label)
    }

    func testTemplateWorkoutStartAndCheckOffSet() {
        let app = launchCleanApp()

        let newWorkout = app.buttons["watch.newWorkout"]
        XCTAssertTrue(newWorkout.waitForExistence(timeout: 15), "Home should load before selecting a template")

        let pushDay = app.buttons["watch.template.Push Day"]
        XCTAssertTrue(scrollToElement(pushDay, in: app, maxSwipes: 5), "Push Day starter template should exist")
        pushDay.tap()

        let benchRow = app.buttons["watch.exercise.Bench Press"]
        XCTAssertTrue(scrollToElement(benchRow, in: app, maxSwipes: 3), "Push Day should pre-populate Bench Press")
        benchRow.tap()

        let toggle1 = app.buttons["watch.set.1.toggle"]
        XCTAssertTrue(toggle1.waitForExistence(timeout: 8), "Set 1 toggle should exist")
        XCTAssertEqual(toggle1.value as? String, "Off", "Template sets should start unchecked")
        toggle1.tap()
        XCTAssertEqual(toggle1.value as? String, "On", "Tapping toggle should mark Set 1 completed")
    }
}
