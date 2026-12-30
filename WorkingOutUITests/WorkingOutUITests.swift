import XCTest

@MainActor
extension XCUIApplication {
    func selectAppTab(_ title: String) {
        // iPad can expose its top tabs as buttons outside the tab bar.
        let bottomTab = tabBars.buttons[title].firstMatch
        let tab = bottomTab.exists ? bottomTab : buttons[title].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    func selectUniqueTab(_ title: String, requireHittable: Bool = false) {
        let bottomTab = tabBars.buttons[title]
        let tab = bottomTab.exists ? bottomTab : buttons[title].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        if requireHittable { XCTAssertTrue(tab.isHittable) }
        tab.tap()
    }
}

@MainActor
extension XCTestCase {
    func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func revealBySwipingUp(_ element: XCUIElement, in app: XCUIApplication, initialWait: TimeInterval = 0) {
        if initialWait > 0 { _ = element.waitForExistence(timeout: initialWait) }
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "Expected element to be visible: \(app.debugDescription)")
    }
}

@MainActor
final class WorkingOutUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }
    override func record(_ issue: XCTIssue) {
        attachScreenshot("Issue screen \(Date().timeIntervalSince1970)")
        super.record(issue)
    }

    func testOptimizationDataPaths() {
        let app = launchApp(startTab: "home", fixture: "optimization_checks")
        defer { app.terminate() }
        let result = app.staticTexts["optimization.checks"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        let finished = NSPredicate(format: "label BEGINSWITH %@", "Optimization checks ")
        expectation(for: finished, evaluatedWith: result)
        waitForExpectations(timeout: 60)
        XCTAssertEqual(result.label, "Optimization checks passed")
    }

    func testCoachPersistenceAndExecutionRegressions() {
        let app = launchApp(startTab: "ai", fixture: "coach_checks")
        defer { app.terminate() }
        let result = app.staticTexts["coach.regression.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        let finished = NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Coach checks passed:", "Coach checks failed:")
        expectation(for: finished, evaluatedWith: result)
        waitForExpectations(timeout: 90)
        print(result.label)
        XCTAssertTrue(result.label.hasPrefix("Coach checks passed:"), result.label)
    }

    func testLocalStorageIntegrationRegressions() {
        checkStorage(fixture: "storage_integration_checks")
    }

    func testCloudHistoryRestorationRegressions() {
        checkStorage(fixture: "icloud_restoration_checks")
    }

    private func checkStorage(fixture: String) {
        let app = launchApp(startTab: "home", fixture: fixture)
        defer { app.terminate() }
        let result = app.staticTexts["storage.acceptance.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 20))
        let finished = NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "PASS:", "FAIL:")
        expectation(for: finished, evaluatedWith: result)
        waitForExpectations(timeout: 120)
        print(result.label)
        XCTAssertTrue(result.label.hasPrefix("PASS:"), result.label)
    }

    func testCoachReviewedRevisionRestoresRemovedSession() throws {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.coachRecoveryFixture.utf8)) as? [String: Any])
        document["programId"] = "ui-restored-slot"
        document["title"] = "Restore UI Program"
        let slots: [[String: Any]] = [
            ["id": "first", "dayOffset": 1, "sessionTemplateId": "recover"],
            ["id": "second", "dayOffset": 2, "sessionTemplateId": "recover"],
        ]
        func json(revision: Int, includeFirst: Bool) throws -> String {
            var value = document
            value["revision"] = revision
            value["weekPatterns"] = [["id": "pattern", "title": "Week", "slots": includeFirst ? slots : [slots[1]]]]
            return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
        }
        func compare(revision: Int, currentRevision: Int, includeFirst: Bool) throws {
            returnToCoachRoot(app)
            let plans = app.buttons["coach.plans.open"]
            revealCoach(plans, in: app); plans.tap()
            openCoachReview(try json(revision: revision, includeFirst: includeFirst), in: app)
            let link = app.buttons["Compare with Restore UI Program · revision \(currentRevision)"]
            revealCoach(link, in: app, attempts: 10); link.tap()
            XCTAssertTrue(app.navigationBars["Review Revision"].waitForExistence(timeout: 5), app.debugDescription)
        }
        func saveRevision() {
            let save = app.buttons["Save Reviewed Revision"]
            revealCoach(save, in: app, attempts: 10); save.tap()
            XCTAssertTrue(app.staticTexts["Reviewed revision saved. Previous results were preserved."].waitForExistence(timeout: 10))
        }

        openCoachReview(try json(revision: 1, includeFirst: true), in: app)
        let activate = app.buttons["coach.plan.activate"]
        revealCoach(activate, in: app); activate.tap()
        let open = app.buttons["coach.plan.open_saved"]
        revealCoach(open, in: app); open.tap()
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "coach.today.session.")).firstMatch
        revealCoach(first, in: app, attempts: 10)
        let occurrenceID = String(first.identifier.dropFirst("coach.today.session.".count))
        XCTAssertFalse(occurrenceID.isEmpty)

        try compare(revision: 2, currentRevision: 1, includeFirst: false)
        let remove = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Remove future prescription:")).firstMatch
        revealCoach(remove, in: app, attempts: 10)
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        saveRevision()

        try compare(revision: 3, currentRevision: 2, includeFirst: true)
        let restore = app.switches["coach.revision.restore." + occurrenceID]
        revealCoach(restore, in: app, attempts: 10)
        XCTAssertEqual(restore.value as? String, "0", "Returning sessions require explicit review")
        restore.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(restore.value as? String, "1")
        saveRevision()

        returnToCoachRoot(app)
        let current = app.buttons["coach.plan.current"]
        revealCoach(current, in: app); current.tap()
        let restored = app.buttons["coach.today.session." + occurrenceID]
        revealCoach(restored, in: app, attempts: 10)
        XCTAssertTrue(restored.label.contains("Planned"), "The selected removed session returns as pending")
        XCTAssertEqual(app.buttons.matching(identifier: restored.identifier).count, 1, "Restoring keeps one occurrence with the original identity")
    }

    func testCoachCalendarExportRetryAndRemoval() {
        let app = launchApp(startTab: "ai", fixture: "coach_calendar_checks")
        defer { app.terminate() }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let calendarPrompt = system.alerts.containing(NSPredicate(
            format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "Pace & Plates", "calendar"
        )).firstMatch
        let allow = calendarPrompt.buttons.matching(NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow"])).firstMatch
        let result = app.staticTexts["coach.calendar.regression.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        // A busy simulator can take a while to show the permission prompt, so watch for it until the checks finish.
        let finished = NSPredicate { _, _ in
            #if targetEnvironment(simulator)
            if calendarPrompt.exists && allow.exists && allow.isHittable { allow.tap() }
            #endif
            return result.label.hasPrefix("Calendar checks passed:") || result.label.hasPrefix("Calendar checks failed:")
        }
        expectation(for: finished, evaluatedWith: nil)
        waitForExpectations(timeout: 60)
        print(result.label)
        XCTAssertTrue(result.label.hasPrefix("Calendar checks passed:"), result.label)
    }

    func testCoachImportReviewTrackingAndCheckIn() {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        waitForElement(app.buttons["coach.add_plan"])
        app.buttons["coach.add_plan"].tap()
        app.buttons["coach.add_plan.paste"].tap()
        let input = app.textViews["coach.import.paste"]
        waitForElement(input)
        input.tap()
        input.typeText(Self.coachProgramFixture)
        let review = app.buttons["coach.import.review"]
        revealCoach(review, in: app, attempts: 8)
        review.tap()
        XCTAssertTrue(app.navigationBars["Review Program"].waitForExistence(timeout: 15), app.debugDescription)
        let custom = app.switches["Create the reviewed custom exercises"]
        revealCoach(custom, in: app, attempts: 10)
        custom.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(custom.value as? String, "1", "Reviewed custom-exercise creation must be explicitly selected")
        let start = app.buttons["coach.plan.activate"]
        revealCoach(start, in: app, attempts: 5)
        XCTAssertTrue(start.isEnabled)
        start.tap()
        let saved = app.buttons["coach.plan.open_saved"]
        revealCoach(saved, in: app, attempts: 8)
        saved.tap()
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "coach.today.session.")).firstMatch
        revealCoach(session, in: app, attempts: 10)
        let occurrenceID = String(session.identifier.dropFirst("coach.today.session.".count))
        app.selectAppTab("Workouts")
        let plannedWorkout = app.buttons["workouts.planned.session." + occurrenceID]
        revealCoach(plannedWorkout, in: app)
        plannedWorkout.tap()
        waitForElement(app.buttons["coach.session.start"])
        app.buttons["coach.session.start"].tap()
        let set = app.buttons["coach.set.press.one"]
        waitForElement(set)
        set.tap()
        _ = recordCoachSet(in: app, reps: 2)
        let finish = app.buttons["coach.workout.finish"]
        revealCoach(finish, in: app, attempts: 6)
        finish.tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 5), "Finish saves the entered set and closes")
        XCTAssertFalse(app.buttons["Save Partial"].exists)
        app.selectAppTab("Coach")
        returnToCoachRoot(app)
        let savedOccurrence = app.buttons["coach.today.session." + occurrenceID]
        revealCoach(savedOccurrence, in: app)
        XCTAssertFalse(savedOccurrence.label.contains("Done"), "Saving must not invent completion")
        savedOccurrence.tap()
        XCTAssertTrue(set.waitForExistence(timeout: 5))
        XCTAssertTrue(set.label.contains("Completed: 2 reps"), "The same planned occurrence retains its entered actual")
    }

    func testCoachDailyEntriesRetainUnknownFields() {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        let nutrition = app.buttons["coach.nutrition.open"]
        revealCoach(nutrition, in: app, attempts: 6)
        nutrition.tap()
        let calories = app.textFields["Calories"]
        waitForElement(calories)
        calories.tap(); calories.typeText("1800")
        let saveNutrition = app.buttons["coach.nutrition.save"]
        revealCoach(saveNutrition, in: app, attempts: 6)
        saveNutrition.tapPastNumberPad { app.staticTexts["coach.checkin.saved"].exists }
        XCTAssertTrue(app.staticTexts["coach.checkin.saved"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        revealCoach(nutrition, in: app, attempts: 6); nutrition.tap()
        waitForElement(app.textFields["Calories"])
        XCTAssertEqual(app.textFields["Calories"].value as? String, "1800.0")
        XCTAssertEqual(app.textFields["Protein"].value as? String, "Not entered")
        app.buttons["Done"].tap()
        let recovery = app.buttons["coach.recovery.open"]
        revealCoach(recovery, in: app, attempts: 6); recovery.tap()
        let soreness = app.textFields["Soreness"]
        revealCoach(soreness, in: app, attempts: 6); soreness.tap(); soreness.typeText("0")
        let saveRecovery = app.buttons["coach.recovery.save"]
        revealCoach(saveRecovery, in: app, attempts: 6)
        saveRecovery.tapPastNumberPad { app.staticTexts["coach.checkin.saved"].exists }
        XCTAssertTrue(app.staticTexts["coach.checkin.saved"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        revealCoach(recovery, in: app, attempts: 6); recovery.tap()
        revealCoach(app.textFields["Soreness"], in: app, attempts: 6)
        XCTAssertEqual(app.textFields["Soreness"].value as? String, "0")
        revealCoach(app.textFields["Energy"], in: app, attempts: 6)
        XCTAssertEqual(app.textFields["Energy"].value as? String, "Not entered")
    }

    private static let coachProgramFixture = """
    {"format":"pace-and-plates.coach-program","schemaVersion":1,"programId":"ui-program","revision":1,"title":"Coach UI Program","goal":"Exercise the reviewed tracking flow","preferredUnits":{"weight":"kg","distance":"km"},"phases":[{"id":"phase","title":"First phase","advanceMode":"scheduled"}],"sessionTemplates":[{"kind":"strength","id":"lift","title":"UI Lift","exercises":[{"id":"press","exercise":{"key":"ui-press","name":"UI Test Press","equipment":[]},"prescriptionBasis":"total","loadBasis":"addedToBodyweight","sets":[{"id":"one","role":"working","target":{"kind":"reps","min":1,"max":2}}]}]}],"weekPatterns":[{"id":"pattern","title":"Week","slots":[{"id":"first","dayOffset":0,"sessionTemplateId":"lift"},{"id":"second","dayOffset":3,"sessionTemplateId":"lift"}]}],"weeks":[{"id":"week","phaseId":"phase","weekPatternId":"pattern"}]}
    """

    func testCoachInvalidImportPreservesTextAndCanBeCorrected() {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        revealCoach(app.buttons["coach.add_plan"], in: app)
        app.buttons["coach.add_plan"].tap()
        revealCoach(app.buttons["coach.add_plan.paste"], in: app)
        app.buttons["coach.add_plan.paste"].tap()
        let input = app.textViews["coach.import.paste"]
        revealCoach(input, in: app)
        XCTAssertFalse(app.buttons["coach.import.review"].isEnabled)
        let invalidJSON = "{\"x\":0}"
        input.tap()
        input.typeText(invalidJSON)
        let hide = app.buttons["keyboard.dismiss"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, invalidJSON)
        app.buttons["coach.import.review"].tap()
        let error = app.staticTexts["coach.import.error"]
        revealCoach(error, in: app)
        XCTAssertFalse(app.navigationBars["Review Program"].exists)
        // Bring the first line back below the title without flicking past it at large text sizes.
        let top = app.navigationBars.firstMatch.frame.maxY
        let bottom = app.buttons["coach.import.review"].frame.minY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<10 {
            if input.exists && input.frame.minY >= top && input.frame.minY + 40 < bottom { break }
            let start = origin.withOffset(CGVector(dx: 20, dy: top + 32))
            let end = origin.withOffset(CGVector(dx: 20, dy: min(top + 185, bottom - 30)))
            if input.exists && input.frame.minY >= top { end.press(forDuration: 0.1, thenDragTo: start) }
            else { start.press(forDuration: 0.1, thenDragTo: end) }
        }
        XCTAssertTrue(input.exists && input.isHittable, "The original JSON must remain reachable for correction")
        XCTAssertEqual(input.value as? String, invalidJSON)
        // Tap past the short first line so UIKit places the caret at the end.
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1)).tap()
        input.typeText(XCUIKeyboardKey.delete.rawValue)
        let remaining = String(invalidJSON.dropLast())
        XCTAssertEqual(input.value as? String, remaining, "Refocusing must leave the JSON editable one character at a time")
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: remaining.count))
        XCTAssertTrue((input.value as? String ?? "").isEmpty, "Correcting JSON first clears the previous text: \(input.value ?? "")")
        input.typeText(Self.coachRecoveryFixture)
        app.buttons["coach.import.review"].tap()
        XCTAssertTrue(app.navigationBars["Review Program"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["coach.import.error"].exists)
        // Leaving review must neither import nor activate the draft.
        returnToCoachRoot(app)
        revealCoach(app.buttons["coach.plans.open"], in: app); app.buttons["coach.plans.open"].tap()
        XCTAssertFalse(app.buttons["Audit Recovery Program"].exists)
    }

    func testCoachPromptPreviewCanBeCopied() {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        app.buttons["coach.add_plan"].tap()
        app.buttons["coach.add_plan.prompt"].tap()
        let preview = app.buttons["coach.prompt.preview"]
        revealCoach(preview, in: app)
        preview.tap()
        let copy = app.buttons["coach.prompt.copy"]
        revealCoach(copy, in: app, attempts: 12)
        copy.tap()
        XCTAssertEqual(copy.label, "Copied")
    }

    func testCoachDraftDuplicateLifecycleSkipAndAttestation() {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        openCoachReview(Self.coachRecoveryFixture, in: app)
        let draft = app.buttons["coach.plan.save_draft"]
        revealCoach(draft, in: app); draft.tap()
        let saved = app.buttons["coach.plan.open_saved"]
        revealCoach(saved, in: app); saved.tap()
        XCTAssertTrue(app.buttons["coach.plan.start"].waitForExistence(timeout: 5))
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "coach.today.session.")).firstMatch
        revealCoach(session, in: app, attempts: 10); session.tap()
        XCTAssertFalse(app.buttons["coach.session.start"].exists, "A draft should explain how to start the plan before offering workout execution")
        XCTAssertFalse(app.alerts["Coach"].exists)
        let attestation = app.alerts["Record Completion"]
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let activate = app.buttons["coach.plan.start"]
        for _ in 0..<8 where !activate.isHittable { app.swipeDown() }
        activate.tap(); app.buttons["Start with These Dates"].tap()
        revealCoach(session, in: app, attempts: 10); session.tap()
        let skip = app.buttons["coach.session.skip"]
        revealCoach(skip, in: app); skip.tap()
        XCTAssertEqual(skip.label, "Undo Skip")
        XCTAssertFalse(app.buttons["coach.session.start"].exists)
        skip.tap()
        XCTAssertEqual(skip.label, "Skip Session")
        app.buttons["coach.session.start"].tap()
        XCTAssertTrue(attestation.waitForExistence(timeout: 5))
        attestation.textFields.firstMatch.tap(); attestation.textFields.firstMatch.typeText("Completed gentle mobility")
        XCTAssertTrue(attestation.buttons["Record"].isEnabled)
        attestation.buttons["Record"].tap()
        XCTAssertTrue(app.buttons["coach.session.start"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Completed"].exists)
        returnToCoachRoot(app)
        revealCoach(app.buttons["coach.plans.open"], in: app); app.buttons["coach.plans.open"].tap()
        openCoachReview(Self.coachRecoveryFixture, in: app)
        let duplicate = app.buttons["Open Audit Recovery Program"]
        revealCoach(duplicate, in: app)
        XCTAssertTrue(app.buttons["coach.plan.save_draft"].exists)
        XCTAssertFalse(app.buttons["coach.plan.save_draft"].isEnabled)
        XCTAssertFalse(app.buttons["coach.plan.activate"].isEnabled)
    }

    private func activateStrengthPlan(in app: XCUIApplication) -> XCUIElement {
        openCoachReview(Self.coachProgramFixture, in: app)
        let custom = app.switches["Create the reviewed custom exercises"]
        revealCoach(custom, in: app)
        custom.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let activate = app.buttons["coach.plan.activate"]
        revealCoach(activate, in: app); activate.tap()
        let saved = app.buttons["coach.plan.open_saved"]
        revealCoach(saved, in: app); saved.tap()
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "coach.today.session.")).firstMatch
        revealCoach(session, in: app, attempts: 10)
        return session
    }

    func testCoachFinishSavesUnrecordedStrengthAndReopensWithoutConfirmation() {
        let app = launchApp(startTab: "ai", fixture: nil)
        defer { app.terminate() }
        let session = activateStrengthPlan(in: app)
        session.tap()
        app.buttons["coach.session.start"].tap()
        let finish = app.buttons["coach.workout.finish"]
        revealCoach(finish, in: app); finish.tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 5), "Finish saves and closes directly")
        XCTAssertFalse(app.buttons["Save Partial"].exists)
        XCTAssertFalse(app.buttons["Record completion with explanation"].exists)
        revealCoach(session, in: app); session.tap()
        XCTAssertFalse(app.buttons["coach.session.start"].exists)
        XCTAssertTrue(app.buttons["coach.workout.finish"].waitForExistence(timeout: 5),
                      "Saving the editor leaves the unfinished execution available to resume")
        let set = app.buttons["coach.set.press.one"]
        XCTAssertTrue(set.waitForExistence(timeout: 5))
        XCTAssertTrue(set.label.contains("Not recorded"), "Unperformed sets must not acquire invented actuals")
    }

    func testCoachStrengthRestoresRecordedSetAfterProcessRelaunch() {
        let app = launchApp(startTab: "ai", fixture: nil, disk: true)
        defer { app.terminate() }
        let session = activateStrengthPlan(in: app)
        let occurrenceID = session.identifier
        session.tap(); app.buttons["coach.session.start"].tap()
        let set = app.buttons["coach.set.press.one"]
        waitForElement(set); set.tap()
        let recorded = recordCoachSet(in: app, reps: 2)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(recorded.waitForExistence(timeout: 10), "Returning to the active workout must preserve its recorded set")
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launch()
        let recovered = app.buttons[occurrenceID]
        revealCoach(recovered, in: app); recovered.tap()
        XCTAssertTrue(recorded.waitForExistence(timeout: 10), "The recorded actual must survive a new app process")
        XCTAssertFalse(set.label.contains("Not recorded"))
        let finish = app.buttons["coach.workout.finish"]
        revealCoach(finish, in: app); finish.tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 5), "Finish saves and closes without changing completion state")
        XCTAssertFalse(app.buttons["Save Partial"].exists)
        app.selectAppTab("Workouts")
        XCTAssertTrue(app.staticTexts["1 result"].waitForExistence(timeout: 10), "Resume must preserve one actual workout")
    }

    func testCoachCanonicalRunRestoresPausedAndSavesPartial() {
        let app = launchApp(startTab: "ai", fixture: nil, recovery: true, disk: true)
        defer { app.terminate() }
        openCoachReview(Self.coachRunningFixture, in: app)
        let activate = app.buttons["coach.plan.activate"]
        revealCoach(activate, in: app); activate.tap()
        let saved = app.buttons["coach.plan.open_saved"]
        revealCoach(saved, in: app); saved.tap()
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "coach.today.session.")).firstMatch
        revealCoach(session, in: app, attempts: 10)
        let occurrenceID = session.identifier
        app.selectAppTab("Runs")
        let plannedRun = app.buttons["runs.planned.session." + occurrenceID.dropFirst("coach.today.session.".count)]
        revealCoach(plannedRun, in: app); plannedRun.tap()
        app.buttons["coach.session.start"].tap()
        waitForElement(app.buttons["Start"]); app.buttons["Start"].tap()
        waitForElement(app.buttons["Pause"])
        XCTAssertTrue(app.otherElements["coach.run.interval"].exists || app.descendants(matching: .any)["coach.run.interval"].exists)
        app.buttons["Pause"].tap()
        waitForElement(app.buttons["Resume"])
        let duration = app.descendants(matching: .any).matching(identifier: "run.tracking.duration").firstMatch
        waitForElement(duration)
        guard let pausedDuration = duration.value as? String else {
            XCTFail("Paused run must expose its recorded duration"); return
        }
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launchEnvironment["UITEST_START_TAB"] = "home"
        app.launch()
        let recovered = app.alerts["Recovered unfinished activity"]
        XCTAssertTrue(recovered.waitForExistence(timeout: 10)); recovered.buttons["OK"].tap()
        waitForElement(app.buttons["home.activeActivity.resume"])
        app.buttons["home.activeActivity.resume"].tap()
        waitForElement(app.buttons["Resume"])
        XCTAssertFalse(app.buttons["Pause"].exists, "Relaunch must not add elapsed time while away")
        let restoredDuration = app.descendants(matching: .any).matching(identifier: "run.tracking.duration").firstMatch
        waitForElement(restoredDuration)
        XCTAssertEqual(restoredDuration.value as? String, pausedDuration, "A new app process must preserve the exact paused duration")
        app.buttons["Stop & Save"].tap()
        XCTAssertTrue(app.buttons["Save Partial"].waitForExistence(timeout: 5)); app.buttons["Save Partial"].tap()
        XCTAssertTrue(app.buttons["home.settings.button"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["home.activeActivity.resume"].exists)
        app.selectAppTab("Coach")
        returnToCoachRoot(app)
        let completed = app.buttons[occurrenceID]
        revealCoach(completed, in: app)
        XCTAssertTrue(completed.label.contains("Partly completed"), "The exact occurrence must receive the saved run outcome")
    }

    private static let coachRunningFixture = """
    {"format":"pace-and-plates.coach-program","schemaVersion":1,"programId":"ui-run","revision":1,"title":"Audit Running Program","goal":"Test run recovery","preferredUnits":{"weight":"kg","distance":"km"},"phases":[{"id":"phase","title":"Phase","advanceMode":"scheduled"}],"sessionTemplates":[{"kind":"running","id":"run","title":"Audit Easy Run","warmup":[],"cooldown":[],"main":[{"kind":"segment","id":"easy","activity":"run","target":{"kind":"duration","seconds":600}}]}],"weekPatterns":[{"id":"pattern","title":"Week","slots":[{"id":"first","dayOffset":0,"sessionTemplateId":"run"}]}],"weeks":[{"id":"week","phaseId":"phase","weekPatternId":"pattern"}]}
    """

    private static let coachRecoveryFixture = """
    {"format":"pace-and-plates.coach-program","schemaVersion":1,"programId":"ui-recovery","revision":1,"title":"Audit Recovery Program","goal":"Test recovery tracking","preferredUnits":{"weight":"kg","distance":"km"},"phases":[{"id":"phase","title":"Phase","advanceMode":"scheduled"}],"sessionTemplates":[{"kind":"recovery","id":"recover","title":"Audit Mobility","instructions":"Gentle mobility"}],"weekPatterns":[{"id":"pattern","title":"Week","slots":[{"id":"first","dayOffset":0,"sessionTemplateId":"recover"}]}],"weeks":[{"id":"week","phaseId":"phase","weekPatternId":"pattern"}]}
    """

    private func openCoachReview(_ json: String, in app: XCUIApplication) {
        let add = app.buttons["coach.add_plan"]
        revealCoach(add, in: app); add.tap()
        app.buttons["coach.add_plan.paste"].tap()
        let input = app.textViews["coach.import.paste"]
        waitForElement(input); input.tap(); input.typeText(json)
        app.buttons["coach.import.review"].tap()
        XCTAssertTrue(app.navigationBars["Review Program"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func returnToCoachRoot(_ app: XCUIApplication) {
        for _ in 0..<7 {
            if app.buttons["coach.plans.open"].exists { return }
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(app.buttons["coach.plans.open"].exists)
    }

    func testInterruptedRunRestoresPausedAfterRelaunch() {
        let app = launchApp(startTab: "home", fixture: nil, recovery: true)
        defer { app.terminate() }
        waitForElement(app.buttons["home.quickActions.startRun"])
        app.buttons["home.quickActions.startRun"].tap()
        waitForElement(app.buttons["Start"])
        app.buttons["Start"].tap()
        waitForElement(app.buttons["Pause"])
        app.buttons["Pause"].tap()
        waitForElement(app.buttons["Resume"])
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launch()
        let recovered = app.alerts["Recovered unfinished activity"]
        XCTAssertTrue(recovered.waitForExistence(timeout: 10))
        recovered.buttons["OK"].tap()
        waitForElement(app.buttons["home.activeActivity.resume"])
        app.buttons["home.activeActivity.resume"].tap()
        waitForElement(app.buttons["Resume"])
        XCTAssertFalse(app.buttons["Pause"].exists, "Recovered activity must stay paused")
    }

    func testHomeScreenshot() {
        let app = launchApp(startTab: "home")

        waitForElement(app.buttons["home.settings.button"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Start Workout"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Start Run"].exists)
        XCTAssertTrue(app.buttons["Log Weight"].exists)
        XCTAssertFalse(app.buttons["Choose Template"].exists)
        XCTAssertFalse(app.buttons["Walk"].exists)
        XCTAssertFalse(app.buttons["Hike"].exists)
        XCTAssertFalse(app.buttons["Cycle"].exists)
        XCTAssertFalse(app.buttons["Row"].exists)
        XCTAssertFalse(app.buttons["home.activeActivity.resume"].exists)

        snapshot("01_home", waitForLoadingIndicator: false)
    }

    func testSettingsNavigationOpensFromHomeToolbar() {
        let app = launchApp(startTab: "home")

        let settingsButton = app.buttons["home.settings.button"]
        waitForElement(settingsButton)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))

        settingsButton.tap()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        waitForAnchor("settings.ready", in: app, timeout: 5)
    }

    func testProfilePickersOpenFromRowCenter() {
        let app = launchApp(startTab: "home")
        defer { app.terminate() }
        openSettingsRoot(in: app)
        for title in ["Height", "Goal Weight"] {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            reveal(row, in: app)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let picker = app.pickerWheels.firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 5), "Center tap did not open \(title)")
            app.buttons["Save"].tap()
            XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        }
    }

    func testUnpairedWatchSettings() {
        let app = launchApp(startTab: "home")
        defer { app.terminate() }
        let settings = app.buttons["home.settings.button"]
        waitForElement(settings)
        settings.tap()
        waitForAnchor("settings.ready", in: app, timeout: 5)
        let sync = app.buttons["Sync Templates & Recents to Watch"]
        revealBySwipingUp(sync, in: app)
        XCTAssertFalse(sync.isEnabled)
        XCTAssertTrue(app.staticTexts["Unavailable"].exists || app.staticTexts["Not Paired"].exists)
        attachScreenshot("watch-status")
    }

    func testHomeOpensTheLinkedCustomWorkoutTemplate() {
        let app = launchApp(startTab: "home", fixture: "home_planned_template")
        defer { app.terminate() }
        let start = app.buttons["home.today.plan.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.navigationBars["Acrobatics"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Back Flip Hold"].waitForExistence(timeout: 5))
    }

    func testHomeQuickActionContextMenusStayScopedToPressedButton() {
        let app = launchApp(startTab: "home")

        let startWorkout = app.buttons["home.quickActions.startWorkout"]
        let startRun = app.buttons["home.quickActions.startRun"]
        waitForElement(startWorkout)
        waitForElement(startRun)

        startWorkout.press(forDuration: 1.1)
        XCTAssertTrue(app.buttons["Choose Template"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Walk"].exists)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(startRun.waitForExistence(timeout: 3))

        startRun.press(forDuration: 1.1)
        XCTAssertTrue(app.buttons["Walk"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Hike"].exists)
        XCTAssertTrue(app.buttons["Cycle"].exists)
        XCTAssertFalse(app.buttons["Choose Template"].exists)
    }

    func testActiveRunKeepsItsActivityTypeAcrossEntryPoints() {
        let app = launchApp(startTab: "home")
        defer { app.terminate() }

        let startRun = app.buttons["home.quickActions.startRun"]
        reveal(startRun, in: app, attempts: 2)
        startRun.tap()

        XCTAssertTrue(app.navigationBars["Tracking Run"].waitForExistence(timeout: 5))
        let start = app.buttons["Start"]
        waitForElement(start)
        start.tap()
        waitForElement(app.buttons["Pause"])

        app.buttons["Done"].tap()
        let resumeActivity = app.buttons["home.activeActivity.resume"]
        waitForElement(resumeActivity)
        XCTAssertTrue(resumeActivity.label.contains("Resume Run"))
        XCTAssertFalse(app.buttons["home.quickActions.startRun"].exists)

        resumeActivity.tap()

        XCTAssertTrue(
            app.navigationBars["Tracking Run"].waitForExistence(timeout: 5),
            "Resuming from Home must preserve the active run type."
        )
        app.buttons["Done"].tap()
        waitForElement(app.buttons["home.activeActivity.resume"])
        snapshot("07_home_resume_after", waitForLoadingIndicator: false)
    }

    func testWatchImportHomeVolumeAndDetails() {
        let app = launchApp(startTab: "home", fixture: "watch_history", disk: true)
        defer { app.terminate() }
        checkHomeChartUnits("Volume", imperial: "You lifted 1,680 lbs this week.",
                            metric: "You lifted 762 kg this week.", in: app)
        let latest = app.buttons["home.recentActivity.workout"]
        reveal(latest, in: app)
        latest.tap()
        waitForElement(app.staticTexts["Logged on Apple Watch"])
        let unchecked = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Set 2 complete")).firstMatch
        revealBySwipingUp(unchecked, in: app)
        XCTAssertEqual(unchecked.value as? String, "Off")
        attachScreenshot("watch-import-details")
    }

    func testWorkoutVolumeChartSurvivesMeasurementSystemChanges() {
        let app = launchApp(startTab: "home", fixture: "picker_history", disk: true)
        defer { app.terminate() }
        checkHomeChartUnits("Volume", imperial: "You lifted 6,640 lbs this week.",
                            metric: "You lifted 3,012 kg this week.", in: app)
    }

    func testHomeRunAndWeightChartsSurviveMeasurementSystemChanges() {
        let app = launchApp(startTab: "home")
        defer { app.terminate() }
        checkHomeChartUnits("Runs", imperial: "Longest activity: 4.1 mi.",
                            metric: "Longest activity: 6.6 km.", in: app)
        checkHomeChartUnits("Weight", imperial: "Down 2.0 lbs over 7 days.",
                            metric: "Down 0.9 kg over 7 days.", in: app)
    }

    func testWorkoutAndRunChartsRefreshAfterReturningFromSettings() {
        let app = launchApp(startTab: "workouts")
        defer { app.terminate() }
        func checkTrends(weight: String, distance: String) {
            app.selectAppTab("Workouts")
            waitForElement(app.staticTexts["You lifted \(weight) in the last 7 days."])
            app.selectAppTab("Runs")
            waitForElement(app.staticTexts["Longest activity: \(distance)."])
        }
        checkTrends(weight: "38,880 lbs", distance: "4.1 mi")
        app.selectAppTab("Home")
        selectMeasurementSystem("Metric", in: app)
        checkTrends(weight: "17,636 kg", distance: "6.6 km")
        app.selectAppTab("Home")
        selectMeasurementSystem("Imperial", in: app)
        checkTrends(weight: "38,880 lbs", distance: "4.1 mi")
    }

    private func selectMeasurementSystem(_ system: String, in app: XCUIApplication) {
        openSettingsRoot(in: app)
        let toggle = app.segmentedControls.buttons[system]
        waitForElement(toggle)
        toggle.tap()
        XCTAssertTrue(toggle.isSelected)
        app.navigationBars["Settings"].buttons.firstMatch.tap()
    }

    private func checkHomeChartUnits(_ name: String, imperial: String, metric: String, in app: XCUIApplication) {
        let chart = app.segmentedControls.buttons[name]
        // The entire chart should be on screen while the settings sheet changes its unit.
        waitForElement(app.buttons["home.settings.button"])
        app.swipeUp()
        reveal(chart, in: app)
        if !chart.isSelected { chart.tap() }
        waitForElement(app.staticTexts[imperial])
        for (system, summary) in [("Metric", metric), ("Imperial", imperial)] {
            selectMeasurementSystem(system, in: app)
            waitForElement(app.staticTexts[summary])
            XCTAssertTrue(chart.isSelected)
            attachScreenshot("home-\(name)-\(system)")
        }
    }

    func testWorkoutsScreenshot() {
        let app = launchApp(startTab: "workouts")
        waitForAnchor("workouts.ready", in: app)
        XCTAssertTrue(app.navigationBars["Workouts"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["You lifted 38,880 lbs in the last 7 days."].waitForExistence(timeout: 5))

        snapshot("02_workouts", waitForLoadingIndicator: false)
    }

    func testRunsScreenshot() {
        let app = launchApp(startTab: "runs")
        waitForAnchor("runs.ready", in: app)
        XCTAssertTrue(app.navigationBars["Runs"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Longest activity: 4.1 mi."].waitForExistence(timeout: 5))

        snapshot("03_runs", waitForLoadingIndicator: false)
    }

    func testWeightScreenshot() {
        let app = launchApp(startTab: "weight")
        waitForAnchor("weight.ready", in: app)
        XCTAssertTrue(app.navigationBars["Weight"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Down 2.0 lbs over 7 days."].waitForExistence(timeout: 5))

        snapshot("04_weight", waitForLoadingIndicator: false)
    }

    func testAppStoreScreenshotSet() {
        let home = launchApp(startTab: "home")
        waitForElement(home.buttons["home.today.plan.start"])
        waitForElement(home.buttons["home.today.plan.options"])
        attachScreenshot("01-home")
        home.terminate()

        let workouts = launchApp(startTab: "workouts")
        waitForAnchor("workouts.ready", in: workouts)
        XCTAssertTrue(workouts.navigationBars["Workouts"].waitForExistence(timeout: 5))
        attachScreenshot("02-workouts")
        let push = workouts.staticTexts["Push Day"]
        revealBySwipingUp(push, in: workouts)
        push.press(forDuration: 0.7)
        let quick = workouts.buttons["Quick View"]
        waitForElement(quick)
        quick.tap()
        waitForElement(workouts.staticTexts["Exercise Breakdown"])
        attachScreenshot("02-breakdown")
        workouts.terminate()

        let coach = launchApp(startTab: "ai")
        XCTAssertTrue(coach.navigationBars["Coach"].waitForExistence(timeout: 5))
        waitForElement(coach.buttons["coach.plans.open"])
        attachScreenshot("03-coach")
        coach.terminate()

        let runs = launchApp(startTab: "runs")
        waitForAnchor("runs.ready", in: runs)
        XCTAssertTrue(runs.navigationBars["Runs"].waitForExistence(timeout: 5))
        attachScreenshot("04-runs")
        let run = runs.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "runs.history.row.")).element(boundBy: 1)
        revealBySwipingUp(run, in: runs)
        run.tap()
        waitForElement(runs.navigationBars["Run Details"])
        runs.segmentedControls.buttons["Stats"].tap()
        waitForElement(runs.staticTexts["Splits"])
        attachScreenshot("04-stats")
        runs.terminate()

        let weight = launchApp(startTab: "weight")
        waitForAnchor("weight.ready", in: weight)
        XCTAssertTrue(weight.navigationBars["Weight"].waitForExistence(timeout: 5))
        attachScreenshot("05-weight")
        weight.terminate()

        let runningAssistant = launchApp(startTab: "ai")
        openLegacyCoach(in: runningAssistant)
        let runningPlans = runningAssistant.buttons["coach.runningPlans"]
        waitForElement(runningPlans)
        attachScreenshot("03-training")
        runningPlans.tap()
        XCTAssertTrue(
            runningAssistant.navigationBars["Running Assistant"]
                .waitForExistence(timeout: 5)
        )
        waitForElement(runningAssistant.staticTexts["5K Momentum"])
        attachScreenshot("06-running-assistant")
        runningAssistant.terminate()
    }

    func testQuickViewShowsWorkoutAndExerciseVolumes() {
        let app = launchApp(startTab: "workouts")
        defer { app.terminate() }
        waitForAnchor("workouts.ready", in: app)
        let workout = app.staticTexts["Push Day"]
        reveal(workout, in: app)
        workout.press(forDuration: 0.7)
        let quickView = app.buttons["Quick View"]
        XCTAssertTrue(quickView.waitForExistence(timeout: 5))
        quickView.tap()
        XCTAssertTrue(app.staticTexts["4620 lbs"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Exercise Breakdown"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "1860 lbs").count, 2)
        XCTAssertTrue(app.staticTexts["900 lbs"].exists)
    }

    func testRunChartSelectionFollowsFingerAndStaysAfterRelease() {
        let app = launchApp(startTab: "runs")
        defer { app.terminate() }
        let summary = app.staticTexts["Longest activity: 4.1 mi."]
        waitForElement(summary)
        // The seven-day plot sits directly below the summary. Aim inside each day's interval.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let middle = origin.withOffset(CGVector(dx: app.frame.width * 0.47, dy: summary.frame.maxY + 100))
        let yesterday = origin.withOffset(CGVector(dx: app.frame.width * 0.73, dy: summary.frame.maxY + 100))
        middle.tap()
        waitForElement(app.staticTexts["Total Distance"])
        waitForElement(app.staticTexts["4.10 mi"].firstMatch)
        middle.press(forDuration: 0.4, thenDragTo: yesterday)
        waitForElement(app.staticTexts["2.40 mi"].firstMatch)
        XCTAssertTrue(app.staticTexts["Total Distance"].exists)
        XCTAssertFalse(app.staticTexts["4.10 mi"].firstMatch.exists)
    }

    func testStairClimbingChartIncludesOlderStepperRecords() {
        let app = launchApp(startTab: "runs", fixture: "stair_history")
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Longest activity: 3.0 mi."].waitForExistence(timeout: 15))
        app.buttons["runs.chart.activity"].tap()
        app.buttons["runs.chart.activity.stairClimbing"].tap()
        XCTAssertTrue(app.staticTexts["Longest activity: 2.0 mi."].waitForExistence(timeout: 5))
    }

    func testRunStatsPreserveFallbackSplitRows() {
        let app = launchApp(startTab: "runs", fixture: "restored_duplicate_runs")
        defer { app.terminate() }
        waitForAnchor("runs.ready", in: app)
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "runs.history.row.")).firstMatch
        reveal(first, in: app)
        // The empty area beside the summary must also open details on wide layouts.
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Run Details"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Stats"].tap()
        XCTAssertTrue(app.staticTexts["Splits"].waitForExistence(timeout: 5))
        app.swipeUp()
        for marker in ["Km 1", "Km 2", "Km 3"] {
            XCTAssertTrue(app.staticTexts[marker].exists)
        }
        XCTAssertFalse(app.staticTexts["Km 4"].exists)
        // One average and three equal fallback paces.
        XCTAssertEqual(app.staticTexts.matching(identifier: "6:40").count, 4)
    }

    func testFindHistoryFiltersEachLogAndOpensWeightDetails() {
        let workouts = launchApp(startTab: "workouts")
        waitForAnchor("workouts.ready", in: workouts)
        let workoutSearch = workouts.textFields["workouts.history.filters.search"]
        reveal(workoutSearch, in: workouts)
        snapshot("09_workout_history_after", waitForLoadingIndicator: false)
        focusAndType("Bench Press", into: workoutSearch, in: workouts)
        XCTAssertTrue(workouts.staticTexts["1 result"].waitForExistence(timeout: 5))
        XCTAssertTrue(workouts.staticTexts["Upper Body Focus"].exists)
        workouts.buttons["workouts.history.filters.clear_filters"].tap()
        XCTAssertTrue(workouts.staticTexts["3 results"].waitForExistence(timeout: 5))

        let thirtyDays = workouts.buttons["workouts.history.filters.range.days30"]
        waitForElement(thirtyDays)
        thirtyDays.tap()
        XCTAssertTrue(workouts.staticTexts["3 results"].waitForExistence(timeout: 5))
        focusAndType("No such workout", into: workoutSearch, in: workouts)
        waitForAnchor("workouts.history.no_results", in: workouts)
        if workouts.keyboards.buttons["Search"].exists {
            workouts.keyboards.buttons["Search"].tap()
            XCTAssertTrue(
                workouts.keyboards.firstMatch.waitForNonExistence(timeout: 2),
                "Submitting workout history search should dismiss the keyboard."
            )
        }
        let clearNoResults = workouts.buttons["workouts.history.no_results.clear_filters"]
        reveal(clearNoResults, in: workouts, attempts: 2)
        clearNoResults.tap()
        XCTAssertTrue(workouts.staticTexts["3 results"].waitForExistence(timeout: 5))
        workouts.terminate()

        let runs = launchApp(startTab: "runs")
        waitForAnchor("runs.ready", in: runs)
        let runSearch = runs.textFields["runs.history.filters.search"]
        reveal(runSearch, in: runs)
        focusAndType("Walk", into: runSearch, in: runs)
        XCTAssertTrue(runs.staticTexts["1 result"].waitForExistence(timeout: 5))
        runs.buttons["runs.history.filters.clear_filters"].tap()
        XCTAssertTrue(runs.staticTexts["3 results"].waitForExistence(timeout: 5))

        if runs.keyboards.buttons["Search"].exists {
            runs.keyboards.buttons["Search"].tap()
            XCTAssertTrue(
                runs.keyboards.firstMatch.waitForNonExistence(timeout: 2),
                "Submitting run history search should dismiss the keyboard."
            )
        }
        let runOptions = runs.scrollViews["runs.history.filters.options"]
        let runningFilter = runs.buttons["runs.history.filters.category.running"]
        for _ in 0..<3 where !runningFilter.isHittable {
            runOptions.swipeLeft()
        }
        waitForElement(runningFilter)
        runningFilter.tap()
        XCTAssertTrue(runs.staticTexts["2 results"].waitForExistence(timeout: 5))
        runs.buttons["runs.history.filters.clear_filters"].tap()
        XCTAssertTrue(runs.staticTexts["3 results"].waitForExistence(timeout: 5))
        runs.terminate()

        let weight = launchApp(startTab: "weight")
        waitForAnchor("weight.ready", in: weight)
        let weightSearch = weight.textFields["weight.history.filters.search"]
        reveal(weightSearch, in: weight)
        focusAndType("184.6", into: weightSearch, in: weight)
        XCTAssertTrue(weight.staticTexts["1 result"].waitForExistence(timeout: 5))

        if weight.keyboards.buttons["Search"].exists {
            weight.keyboards.buttons["Search"].tap()
        }
        let matchingWeight = weight.staticTexts["184.6 lbs"]
        reveal(matchingWeight, in: weight)
        matchingWeight.tap()
        XCTAssertTrue(weight.staticTexts["Weight Entry"].waitForExistence(timeout: 5))
    }

    func testLateWearableDuplicatesRefreshPendingCount() {
        // Launch maintenance inserts these rows after Workouts first appears.
        let app = launchApp(startTab: "workouts", fixture: "wearable_inbox_duplicates")
        defer { app.terminate() }
        checkWearableBadgeAndOpenInbox(in: app, expectedPendingCount: 1)
        XCTAssertEqual(wearableInboxItems(in: app).count, 1)
        XCTAssertTrue(app.staticTexts["132 bpm"].waitForExistence(timeout: 5))
    }

    func testWearableInboxConsolidatesOuraDuplicatesAndKeepsHeartRate() {
        let app = openRepairedWearableInbox(
            fixture: "wearable_inbox_duplicates",
            expectedPendingCount: 1
        )

        XCTAssertTrue(app.staticTexts["132 bpm"].waitForExistence(timeout: 5))
        XCTAssertEqual(
            wearableInboxItems(in: app).count,
            1,
            "Expected duplicate Oura imports to consolidate into one local inbox row."
        )
    }

    func testWearableInboxKeepsSameTimeOuraRowsWithDistinctSyncIdentifiers() {
        let app = openRepairedWearableInbox(
            fixture: "wearable_inbox_distinct_oura_sync_ids",
            expectedPendingCount: 2
        )

        XCTAssertEqual(
            wearableInboxItems(in: app).count,
            2,
            "Different nonempty Health sync identifiers must remain separate workouts."
        )
    }

    func testWearableInboxDoesNotTreatCourageAsOura() {
        let app = openRepairedWearableInbox(
            fixture: "wearable_inbox_courage_source",
            expectedPendingCount: 2
        )

        XCTAssertEqual(
            wearableInboxItems(in: app).count,
            2,
            "A source merely containing the letters 'oura' must not use Oura deduplication."
        )
    }

    func testWearableInboxConsolidatesOuraAndAppleWatchAndKeepsHeartRate() {
        let app = openRepairedWearableInbox(
            fixture: "wearable_inbox_oura_apple_watch",
            expectedPendingCount: 1
        )

        XCTAssertEqual(
            wearableInboxItems(in: app).count,
            1,
            "Near-identical Oura and Apple Watch strength records should share one inbox row."
        )
        XCTAssertTrue(
            app.staticTexts["137 bpm"].waitForExistence(timeout: 5),
            "The consolidated row should retain the available Apple Watch heart rate."
        )
    }

    private func openReplacementWorkout(fixture: String) -> XCUIApplication {
        let app = launchApp(startTab: "workouts", fixture: fixture)
        waitForAnchor("workouts.ready", in: app)
        let workout = app.staticTexts["Replacement Linked Workout"]
        reveal(workout, in: app)
        waitForElement(workout)
        workout.tap()
        XCTAssertTrue(app.navigationBars["Replacement Linked Workout"].waitForExistence(timeout: 5))
        return app
    }

    func testWearableReplacementAcrossBatchesPreservesLinkAndUsesCorrectedMetrics() {
        let app = openReplacementWorkout(fixture: "wearable_inbox_replacement_batches")
        XCTAssertTrue(app.staticTexts["137"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Avg bpm"].exists)
        XCTAssertTrue(app.staticTexts["425"].exists)
        XCTAssertFalse(
            app.staticTexts["111"].exists,
            "A higher-version replacement must not leave stale heart-rate data."
        )
    }

    func testRetiredWearableReplacementDoesNotResurrectAnOlderUUID() {
        let app = openReplacementWorkout(fixture: "wearable_inbox_replacement_retirement")
        XCTAssertFalse(
            app.staticTexts["Avg bpm"].exists,
            "Expiring the replacement tombstone should clear the retired Health link."
        )
        XCTAssertFalse(
            app.staticTexts["137"].exists,
            "The old replacement metrics must not be resurrected through a retired alias."
        )
    }

    func testCardioInboxLinksOuraMetricsToSuggestedWalkWithoutDuplicate() {
        let app = launchApp(
            startTab: "runs",
            fixture: "cardio_inbox_unique_match"
        )
        waitForAnchor("runs.ready", in: app)

        let inbox = app.buttons["runs.cardioInbox"]
        waitForElement(inbox)
        let pendingCount = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "1 pending"),
            object: inbox
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [pendingCount], timeout: 5),
            .completed
        )

        inbox.tap()
        XCTAssertTrue(app.navigationBars["Cardio Inbox"].waitForExistence(timeout: 5))
        waitForAnchor("cardio.inbox.ready", in: app)
        XCTAssertTrue(app.staticTexts["Oura"].exists)
        XCTAssertTrue(app.staticTexts["112 bpm"].exists)
        XCTAssertTrue(app.staticTexts["Suggested match"].exists)
        snapshot("11_cardio_inbox_after", waitForLoadingIndicator: false)

        let link = app.buttons["Link Suggested Activity"]
        waitForElement(link)
        link.tap()
        waitForAnchor("cardio.inbox.empty", in: app)

        app.navigationBars["Cardio Inbox"].buttons.firstMatch.tap()
        waitForAnchor("runs.ready", in: app)
        XCTAssertTrue(
            app.staticTexts["1 result"].waitForExistence(timeout: 5),
            "Linking Oura metrics must not insert a duplicate walk."
        )

        let linkedWalk = app.staticTexts["2.1 mi • 228 kcal"]
        reveal(linkedWalk, in: app)
        linkedWalk.tap()
        XCTAssertTrue(app.navigationBars["Run Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts["Heart-rate data from Oura"]
                .waitForExistence(timeout: 5)
        )
    }

    private func openBackupSettings(in app: XCUIApplication) {
        openSettingsRoot(in: app)
        openSettingsSubpage("Backup & Data", in: app, returnToSettings: false)
    }

    func testBackupConfirmationsCanBeCanceledWithoutChangingHistory() {
        let app = launchApp(startTab: "home", fixture: "core_tabs")
        defer { app.terminate() }
        openBackupSettings(in: app)

        let confirmations: [(button: String, title: String)] = [
            ("Export Data", "Export Data?"),
            ("Import Data", "Import Data?"),
            ("Remove All Duplicates", "Remove Duplicates?"),
            ("Delete All Data", "Delete All Data?"),
        ]
        for confirmation in confirmations {
            app.buttons[confirmation.button].tap()
            let alert = app.alerts[confirmation.title]
            waitForElement(alert)
            alert.buttons["Cancel"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        }

        // The last confirmation scrolls the first row out of the lazy list.
        let reopen = app.buttons["Export Data"]
        for _ in 0..<3 where !reopen.exists || !reopen.isHittable {
            app.swipeDown()
        }
        waitForElement(reopen)
        reopen.tap()
        let export = app.alerts["Export Data?"]
        waitForElement(export)
        export.buttons["Cancel"].tap()
        XCTAssertTrue(export.waitForNonExistence(timeout: 5))

        app.selectAppTab("Workouts")
        waitForAnchor("workouts.ready", in: app)
        waitForElement(app.staticTexts["Upper Body Focus"])
        XCTAssertTrue(app.staticTexts["3 results"].exists)
    }

    func testBackupExportOpensShareSheetAndCancellationDoesNotClaimSuccess() {
        let app = launchApp(startTab: "home", fixture: "core_tabs")
        defer { app.terminate() }
        openBackupSettings(in: app)

        app.buttons["Export Data"].tap()
        let confirmation = app.alerts["Export Data?"]
        waitForElement(confirmation)
        confirmation.buttons["Export"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))

        // These actions exist in the real system activity controller, not in Settings.
        let copyAction = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Copy")).firstMatch
        waitForElement(copyAction)
        let close = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["Close", "Cancel"])
        ).firstMatch
        waitForElement(close)
        close.tap()
        XCTAssertTrue(copyAction.waitForNonExistence(timeout: 5))
        XCTAssertFalse(
            app.staticTexts["Export complete"].waitForExistence(timeout: 1),
            "Closing the share sheet does not mean a backup was saved."
        )

        // Verify the destination is interactive again after the system sheet closes.
        app.buttons["Import Data"].tap()
        let importConfirmation = app.alerts["Import Data?"]
        waitForElement(importConfirmation)
        importConfirmation.buttons["Cancel"].tap()
    }

    func testBackupImportOpensDocumentPickerAndCanBeCanceled() {
        let app = launchApp(startTab: "home", fixture: "core_tabs")
        defer { app.terminate() }
        openBackupSettings(in: app)

        app.buttons["Import Data"].tap()
        let confirmation = app.alerts["Import Data?"]
        waitForElement(confirmation)
        confirmation.buttons["Import"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))

        // The iPad document browser initially collapses Search into a toolbar button.
        // Waiting for the source alert to disappear avoids matching its Cancel button.
        let cancel = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["Close", "Cancel"])
        ).firstMatch
        waitForElement(cancel)
        let search = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["Search"].exists || app.searchFields.firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [search], timeout: 10), .completed,
                       "Expected the native document browser's search control.")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)

        app.buttons["Import Data"].tap()
        waitForElement(confirmation)
        confirmation.buttons["Cancel"].tap()
    }

    func testBackupDeduplicateShowsCompletionAndPreservesDistinctWorkouts() {
        let app = launchApp(startTab: "home", fixture: "core_tabs")
        defer { app.terminate() }
        openBackupSettings(in: app)

        app.buttons["Remove All Duplicates"].tap()
        let confirmation = app.alerts["Remove Duplicates?"]
        waitForElement(confirmation)
        confirmation.buttons["Remove"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        let result = app.alerts.firstMatch
        waitForElement(result)
        XCTAssertTrue(
            result.staticTexts.matching(
                NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "No duplicates found", "Removed ")
            ).firstMatch.exists,
            "Deduplication must report its result on the visible Backup page."
        )
        result.buttons["OK"].tap()

        app.selectAppTab("Workouts")
        waitForAnchor("workouts.ready", in: app)
        waitForElement(app.staticTexts["Upper Body Focus"])
        XCTAssertTrue(app.staticTexts["3 results"].exists)
    }

    func testBackupDeleteRemovesOnlyIsolatedFixtureHistory() {
        // launchApp enables UITEST_MODE: the app uses an isolated in-memory store.
        // Keep this app process alive; relaunching would create and seed a new store.
        let app = launchApp(startTab: "workouts", fixture: "core_tabs")
        defer { app.terminate() }
        waitForAnchor("workouts.ready", in: app)
        waitForElement(app.staticTexts["Upper Body Focus"])
        XCTAssertTrue(app.staticTexts["3 results"].exists)
        app.selectAppTab("Runs")
        waitForAnchor("runs.ready", in: app)
        XCTAssertTrue(app.staticTexts["Longest activity: 4.1 mi."].waitForExistence(timeout: 5))
        app.selectAppTab("Weight")
        waitForAnchor("weight.ready", in: app)
        XCTAssertTrue(app.staticTexts["Down 2.0 lbs over 7 days."].waitForExistence(timeout: 5))

        app.selectAppTab("Home")
        openBackupSettings(in: app)
        app.buttons["Delete All Data"].tap()
        let confirmation = app.alerts["Delete All Data?"]
        waitForElement(confirmation)
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
            "Retained recovery copies, existing iCloud records, Apple Health data, original library photos, and exported backups are kept.")).firstMatch.exists,
                      "Local deletion must disclose the history copies it retains")
        confirmation.buttons["Delete"].tap()
        let result = app.alerts["Backup & Data"]
        waitForElement(result)
        XCTAssertTrue(result.staticTexts.matching(NSPredicate(format: "label == %@",
            "Current app history has been removed from this device. Retained recovery copies, existing iCloud records, Apple Health data, original library photos, and exported backups were kept.")).firstMatch.exists)
        result.buttons["OK"].tap()

        app.selectAppTab("Workouts")
        waitForAnchor("workouts.ready", in: app)
        waitForElement(app.staticTexts["No workouts yet"])
        waitForElement(app.buttons["Start First Workout"])
        XCTAssertFalse(app.staticTexts["Upper Body Focus"].exists)

        app.selectAppTab("Runs")
        waitForAnchor("runs.ready", in: app)
        waitForElement(app.staticTexts["No Runs Logged"])
        waitForElement(app.buttons["Start First Run"])
        XCTAssertFalse(app.staticTexts["Longest activity: 4.1 mi."].exists)

        app.selectAppTab("Weight")
        waitForAnchor("weight.ready", in: app)
        waitForElement(app.staticTexts["No Weight Logged"])
        XCTAssertFalse(app.staticTexts["Down 2.0 lbs over 7 days."].exists)
    }

    func testSettingsScreenshot() {
        let app = launchApp(startTab: "home")

        openSettingsRoot(in: app)
        openSettingsSubpage("Health & Sync", in: app, snapshotName: "05a_settings_health_sync")
        openSettingsSubpage("Backup & Data", in: app, snapshotName: "05c_settings_backup_data")
        openSettingsSubpage("Developer", in: app, snapshotName: "05d_settings_developer")
        for _ in 0..<4 {
            app.swipeDown()
        }

        snapshot("05_settings", waitForLoadingIndicator: false)
    }

    func testEmptyStatePrimaryActions() {
        let workouts = launchApp(startTab: "workouts", fixture: nil)
        waitForAnchor("workouts.ready", in: workouts)
        XCTAssertTrue(workouts.buttons["Start First Workout"].waitForExistence(timeout: 5))
        XCTAssertTrue(workouts.buttons["Choose Template"].exists)
        workouts.terminate()

        let runs = launchApp(startTab: "runs", fixture: nil)
        waitForAnchor("runs.ready", in: runs)
        XCTAssertTrue(runs.buttons["Start First Run"].waitForExistence(timeout: 5))
        XCTAssertTrue(runs.buttons["Log Past Run"].exists)
        XCTAssertTrue(runs.buttons["Check Health Inbox"].exists)
        runs.terminate()

        let weight = launchApp(startTab: "weight", fixture: nil)
        waitForAnchor("weight.ready", in: weight)
        XCTAssertTrue(weight.buttons["Log Weight"].waitForExistence(timeout: 5))
        XCTAssertTrue(weight.buttons["Import from Health"].exists)
        weight.terminate()
    }

    func testCoachRestDayAndChangingRecordedMeasurements() {
        let app = launchApp(startTab: "home", fixture: "coach_progress", disk: true)
        defer { app.terminate() }
        let badge = app.staticTexts["home.today.badge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        let plan = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Plan'"), object: badge)
        XCTAssertEqual(XCTWaiter.wait(for: [plan], timeout: 8), .completed)
        app.selectAppTab("Coach")
        let progress = app.buttons["coach.progress.open"]
        revealCoach(progress, in: app)
        progress.tap()
        let metric = app.buttons["coach.progress.metric"]
        revealCoach(metric, in: app)
        for (index, label) in ["Load", "Reps", "Time", "Load"].enumerated() {
            if index > 0 {
                metric.tap()
                app.buttons[label].firstMatch.tap()
            }
            let values = app.buttons["Values · Actual " + label.lowercased()]
            XCTAssertTrue(values.waitForExistence(timeout: 5), app.debugDescription)
        }
    }

    func testCoachSurfaceAndHistoryNavigation() {
        let app = launchApp(startTab: "ai")

        XCTAssertTrue(app.navigationBars["Coach"].waitForExistence(timeout: 5))
        openLegacyCoach(in: app)
        let historyButton = app.buttons["Coach history"]
        waitForElement(historyButton)
        historyButton.tap()
        XCTAssertTrue(app.navigationBars["AI History"].waitForExistence(timeout: 5))
    }

    func testAIAskSupportsGuidedAndFreeFormQuestions() {
        let app = launchApp(startTab: "ai")

        openAIAsk(in: app)
        let questionField = app.textFields["ai.question.field"]
        waitForElement(questionField)
        let promptIDs = [
            "strength-block",
            "endurance-build",
            "hybrid-strength-cardio",
            "health-recovery-audit",
            "muscle-gain-nutrition",
            "running-speed-endurance",
        ]
        waitForElement(app.buttons["ai.quickPrompt.strength-block"])
        snapshot("08_ai_ask_after", waitForLoadingIndicator: false)

        for promptID in promptIDs {
            let identifier = "ai.quickPrompt.\(promptID)"
            for _ in 0..<4 where !app.buttons[identifier].exists {
                app.swipeUp()
            }
            waitForElement(app.buttons[identifier])
            XCTAssertEqual(app.buttons.matching(identifier: identifier).count, 1)
        }

        focusAndType("How should I pace an easy run?", into: questionField, in: app)
        let send = app.buttons["ai.question.send"]
        waitForElement(send)
        send.tap()

        XCTAssertTrue(app.staticTexts["How should I pace an easy run?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ai.promptIdeas.menu"].waitForExistence(timeout: 5))
        XCTAssertEqual(questionField.value as? String, "Ask a question…")
    }

    func testAIAskReflowsAtAccessibilityTextSize() {
        let app = launchApp(
            startTab: "ai",
            contentSizeCategory: "UICTContentSizeCategoryAccessibilityL"
        )

        openAIAsk(in: app)
        let strength = app.buttons["ai.quickPrompt.strength-block"]
        let endurance = app.buttons["ai.quickPrompt.endurance-build"]
        waitForElement(strength)
        waitForElement(endurance)

        XCTAssertEqual(strength.frame.minX, endurance.frame.minX, accuracy: 2)
        XCTAssertGreaterThan(endurance.frame.minY, strength.frame.maxY)
        XCTAssertTrue(app.textFields["ai.question.field"].exists)
        snapshot("10_ai_ask_accessibility_after", waitForLoadingIndicator: false)
    }

    func testToolbarActionSheetsAndCoachOwnsRunningPlans() {
        let workouts = launchApp(startTab: "workouts")
        waitForAnchor("workouts.ready", in: workouts)
        workouts.buttons["Add Workout"].tap()
        XCTAssertTrue(workouts.navigationBars["Workout Actions"].waitForExistence(timeout: 5))
        waitForElement(workouts.buttons["workouts.action.start_now"])
        XCTAssertTrue(workouts.buttons["workouts.action.log_past"].exists)
        XCTAssertTrue(workouts.buttons["workouts.action.use_template"].exists)
        workouts.buttons["Cancel"].tap()
        workouts.terminate()

        let runs = launchApp(startTab: "runs")
        waitForAnchor("runs.ready", in: runs)
        runs.buttons["Track Activity"].tap()
        XCTAssertTrue(runs.navigationBars["Activity Actions"].waitForExistence(timeout: 5))
        waitForElement(runs.buttons["runs.action.start_now"])
        XCTAssertTrue(runs.buttons["runs.action.log_past"].exists)
        XCTAssertTrue(runs.buttons["runs.action.import_health"].exists)
        runs.buttons["Cancel"].tap()

        XCTAssertFalse(runs.buttons["Running Assistant"].exists)
        runs.terminate()

        let coach = launchApp(startTab: "ai")
        XCTAssertTrue(coach.navigationBars["Coach"].waitForExistence(timeout: 5))
        openLegacyCoach(in: coach)
        let runningPlans = coach.buttons["coach.runningPlans"]
        waitForElement(runningPlans)
        runningPlans.tap()
        XCTAssertTrue(coach.navigationBars["Running Assistant"].waitForExistence(timeout: 5))
        coach.buttons["Close"].tap()
        coach.terminate()

        let weight = launchApp(startTab: "weight")
        waitForAnchor("weight.ready", in: weight)
        weight.buttons["weight.toolbar.actions"].tap()
        XCTAssertTrue(weight.navigationBars["Weight Actions"].waitForExistence(timeout: 5))
        waitForElement(weight.buttons["weight.action.start_now"])
        XCTAssertTrue(weight.buttons["weight.action.import_health"].exists)
        weight.buttons["Cancel"].tap()
        weight.terminate()
    }

    func testPastRunKeyboardDismissalKeepsTheFormOpen() {
        let app = launchApp(startTab: "runs", fixture: nil)
        defer { app.terminate() }
        let log = app.buttons["Log Past Run"]
        waitForElement(log)
        log.tap()
        let hide = app.buttons["keyboard.dismiss"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tapPastNumberPad { !hide.exists }
        XCTAssertTrue(hide.waitForNonExistence(timeout: 5))
        let calories = app.textFields["kcal"]
        reveal(calories, in: app)
        calories.tap()
        calories.typeText("120")
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tapPastNumberPad { !hide.exists }
        XCTAssertTrue(hide.waitForNonExistence(timeout: 5))
        XCTAssertEqual(calories.value as? String, "120")
        app.navigationBars["Log Past Run"].buttons["Cancel"].tap()
        XCTAssertTrue(log.waitForExistence(timeout: 5))
    }

    func testCancellingWeightEntryKeepsPreferredUnit() {
        let app = launchApp(startTab: "home", fixture: nil)
        defer { app.terminate() }
        let log = app.buttons["home.today.weight.log"]
        XCTAssertTrue(log.waitForExistence(timeout: 15))
        log.tap()
        let unit = app.buttons["weight.log.unit"]
        XCTAssertTrue(unit.waitForExistence(timeout: 5), app.debugDescription)
        let hide = app.buttons["keyboard.dismiss"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tapPastNumberPad { !hide.exists }
        XCTAssertTrue(hide.waitForNonExistence(timeout: 5))
        XCTAssertTrue(unit.label.contains("Pounds (lbs)"), unit.label)
        unit.tap()
        app.buttons["Kilograms (kg)"].tap()
        XCTAssertTrue(unit.label.contains("Kilograms (kg)"), unit.label)
        app.navigationBars["Log Weight"].buttons["Cancel"].tap()
        log.tap()
        XCTAssertTrue(unit.waitForExistence(timeout: 5))
        XCTAssertTrue(unit.label.contains("Pounds (lbs)"), unit.label)
    }

    private func launchApp(
        startTab: String,
        fixture: String? = "core_tabs",
        contentSizeCategory: String? = nil,
        recovery: Bool = false,
        disk: Bool = false
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["UITEST_MODE"] = "1"
        if recovery { app.launchEnvironment["UITEST_RUN_RECOVERY"] = "1" }
        if disk { app.launchEnvironment["UITEST_COACH_DISK"] = "1" }
        if let fixture {
            app.launchEnvironment["UITEST_FIXTURE"] = fixture
        }
        app.launchEnvironment["UITEST_RESET_STATE"] = "1"
        app.launchEnvironment["UITEST_START_TAB"] = startTab
        if let contentSizeCategory {
            app.launchArguments += [
                "-UIPreferredContentSizeCategoryName",
                contentSizeCategory
            ]
        }
        setupSnapshot(app)
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        return app
    }

    private func openLegacyCoach(in app: XCUIApplication) {
        let ask = app.buttons["coach.ask"]
        if ask.waitForExistence(timeout: 3), ask.isHittable {
            ask.tap()
            return
        }

        // At accessibility sizes iPad can move the action into the toolbar menu.
        let more = app.navigationBars.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'More'")
        ).firstMatch
        waitForElement(more)
        more.tap()
        let menuItem = app.buttons.matching(
            NSPredicate(format: "identifier == 'coach.ask' OR label == 'Ask Coach'")
        ).firstMatch
        waitForElement(menuItem)
        menuItem.tap()
    }

    private func openAIAsk(in app: XCUIApplication) {
        openLegacyCoach(in: app)
        XCTAssertTrue(app.navigationBars["Coach"].waitForExistence(timeout: 5))
        let askMode = app.segmentedControls.buttons["Ask"]
        waitForElement(askMode)
        askMode.tap()

        let askAI = app.buttons["Ask AI"]
        waitForElement(askAI)
        if !askAI.isHittable { app.swipeUp() }
        askAI.tap()

        XCTAssertTrue(app.navigationBars["AI Assistant"].waitForExistence(timeout: 5))
    }

    private func openRepairedWearableInbox(
        fixture: String,
        expectedPendingCount: Int
    ) -> XCUIApplication {
        // Seed a previous session so the first Workouts sync sees the saved inbox.
        // Launch maintenance can otherwise insert the fixture after that sync.
        let app = launchApp(startTab: "home", fixture: fixture, disk: true)
        waitForElement(app.buttons["home.settings.button"])
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launchEnvironment.removeValue(forKey: "UITEST_FIXTURE")
        app.launchEnvironment["UITEST_START_TAB"] = "workouts"
        app.launch()
        checkWearableBadgeAndOpenInbox(in: app, expectedPendingCount: expectedPendingCount)
        return app
    }

    private func checkWearableBadgeAndOpenInbox(in app: XCUIApplication, expectedPendingCount: Int) {
        waitForAnchor("workouts.ready", in: app)

        let inbox = app.buttons["workouts.wearableInbox"]
        waitForElement(inbox)
        let pendingCount = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "label == %@",
                "Workout Inbox, \(expectedPendingCount) pending"
            ),
            object: inbox
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [pendingCount], timeout: 5),
            .completed,
            "Expected \(expectedPendingCount) repaired wearable inbox item(s)."
        )

        XCTAssertTrue(inbox.wait(for: \.isHittable, toEqual: true, timeout: 5))
        inbox.tap()
        XCTAssertTrue(app.navigationBars["Workout Inbox"].waitForExistence(timeout: 5))
        waitForElement(wearableInboxItems(in: app).firstMatch)
    }

    private func wearableInboxItems(in app: XCUIApplication) -> XCUIElementQuery {
        // SwiftUI propagates a container accessibility identifier to several
        // descendants. Count the one title label rendered per inbox row instead.
        app.staticTexts.matching(
            NSPredicate(format: "label == %@", "Strength Training")
        )
    }

    private func waitForAnchor(_ identifier: String, in app: XCUIApplication, timeout: TimeInterval = 10) {
        let anchor = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        waitForElement(anchor, timeout: timeout)
    }

    private func waitForElement(_ element: XCUIElement, timeout: TimeInterval = 10) {
        XCTAssertTrue(
            element.waitForExistence(timeout: timeout),
            "Expected element to exist: \(element)"
        )
    }

    private func recordCoachSet(in app: XCUIApplication, reps: Int) -> XCUIElement {
        let field = app.textFields["Reps, optional"]
        waitForElement(field)
        field.tap()
        field.typeText(String(reps))
        XCTAssertEqual(field.value as? String, String(reps))
        let hide = app.keyboards.buttons["Hide keyboard"].firstMatch
        if hide.exists && hide.isHittable { hide.tap() }
        let save = app.buttons["coach.set.save"]
        // Anchor gestures inside the Log Set sheet even in a short iPad window.
        let header = app.navigationBars["Log Set"]
        for _ in 0..<8 {
            if save.exists && save.isHittable { break }
            let top = header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            top.withOffset(CGVector(dx: 0, dy: 160)).press(
                forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 12))
            )
        }
        XCTAssertTrue(save.isHittable)
        save.tapPastNumberPad(at: CGVector(dx: 0.2, dy: 0.5)) { !header.exists }
        XCTAssertTrue(header.waitForNonExistence(timeout: 5), "Recording must close the editor")
        // The prescription also contains “2 reps”. Only the completed result proves a save.
        let recorded = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "coach.set.press.one", "Completed: \(reps) reps"
        )).firstMatch
        XCTAssertTrue(recorded.waitForExistence(timeout: 5))
        return recorded
    }

    private func revealCoach(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6) {
        if !element.exists { _ = element.waitForExistence(timeout: 2) }
        let pinnedIDs = ["coach.plan.activate", "coach.plan.save_draft", "coach.plan.next_step", "coach.import.review", "coach.prompt.paste_reply", "coach.prompt.copy"]
        for attempt in 0...attempts {
            let footerTop = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", pinnedIDs)).allElementsBoundByIndex
                .filter { $0.frame.minY > app.frame.midY && $0.frame.intersects(app.frame) }.map { $0.frame.minY }.min() ?? app.frame.maxY
            let navigationBottom = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : app.frame.minY
            // A visible row label does not guarantee that the switch thumb clears the pinned footer.
            let switchVisible = !element.exists || element.elementType != .switch || (element.frame.midY > navigationBottom + 12 && element.frame.midY < footerTop - 12)
            let clearsFooter = !element.exists || pinnedIDs.contains(element.identifier) || element.frame.midY < footerTop - 12
            if element.exists && element.isHittable && switchVisible && clearsFooter { return }
            guard attempt < attempts else { break }
            if let scroller = app.frontScroller {
                let frame = scroller.frame
                let keyboard = app.keyboards.firstMatch
                let keyboardTop = keyboard.exists && keyboard.frame.height > 0 ? keyboard.frame.minY : app.frame.maxY
                let tabTop = app.tabBars.allElementsBoundByIndex.filter { $0.frame.minY > app.frame.midY && $0.frame.height > 0 }.map { $0.frame.minY }.min() ?? app.frame.maxY
                let pinnedTop = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", pinnedIDs)).allElementsBoundByIndex
                    .filter { $0.frame.minY > app.frame.midY && $0.frame.intersects(app.frame) }.map { $0.frame.minY }.min() ?? app.frame.maxY
                let bottom = min(frame.maxY, keyboardTop, tabTop, pinnedTop, app.frame.maxY) - 24
                let top = max(frame.minY, app.frame.minY) + 40
                guard bottom > top + 30 else { break }
                let towardTop = element.exists && element.frame.maxY <= top
                scroller.scrollForm(from: top, to: bottom, towardTop: towardTop)
            } else { app.swipeUp() }
        }
        XCTFail("Expected Coach control to become visible: \(element)\n\(app.debugDescription)")
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6) {
        waitForElement(element)
        if waitUntilHittable(element, timeout: 2) {
            return
        }

        for _ in 0..<attempts {
            app.swipeUp()
            if waitUntilHittable(element, timeout: 1) {
                return
            }
        }

        XCTFail("Expected element to become hittable: \(element)")
    }

    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let hittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: element
        )
        return XCTWaiter().wait(for: [hittable], timeout: timeout) == .completed
    }

    private func focusAndType(
        _ text: String,
        into field: XCUIElement,
        in app: XCUIApplication
    ) {
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) {
            field.tap()
        }
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForExistence(timeout: 3),
            "Expected the keyboard after focusing: \(field)"
        )
        field.typeText(text)
    }

    private func openSettingsRoot(in app: XCUIApplication) {
        let settingsButton = app.buttons["home.settings.button"]
        waitForElement(settingsButton)
        settingsButton.tap()

        waitForAnchor("settings.ready", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    private func openSettingsSubpage(
        _ title: String,
        in app: XCUIApplication,
        returnToSettings: Bool = true,
        snapshotName: String? = nil
    ) {
        let button = app.buttons[title]
        for _ in 0..<5 where !button.exists {
            app.swipeUp()
        }
        waitForElement(button)
        button.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
        if let snapshotName {
            snapshot(snapshotName, waitForLoadingIndicator: false)
        }
        if returnToSettings {
            app.navigationBars[title].buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }
    }
}
