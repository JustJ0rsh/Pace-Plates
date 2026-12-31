import XCTest

@MainActor
final class CoachImportGuidanceUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    override func record(_ issue: XCTIssue) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Import guidance issue \(Date().timeIntervalSince1970)"
        attachment.lifetime = .keepAlways
        add(attachment)
        super.record(issue)
    }

    func testAddPlanSeparatesPasteAndFileWithoutTitleOverlap() {
        let app = launch()
        defer { app.terminate() }
        tap(app.buttons["coach.add_plan"], in: app)
        let title = app.navigationBars["Add Plan"]
        let paste = app.buttons["coach.add_plan.paste"]
        reveal(paste, in: app)
        XCTAssertGreaterThanOrEqual(paste.frame.minY, title.frame.maxY, "The first import choice must be below the navigation title.")
        XCTAssertEqual(paste.label, "Paste Program JSON")
        XCTAssertTrue(app.buttons["coach.add_plan.file"].exists)
        paste.tap()
        XCTAssertTrue(app.navigationBars["Paste Program JSON"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews["coach.import.paste"].exists)
        XCTAssertFalse(app.buttons["coach.import.review"].isEnabled)
        app.navigationBars["Paste Program JSON"].buttons.element(boundBy: 0).tap()
        tap(app.buttons["coach.add_plan.file"], in: app)
        XCTAssertTrue(app.navigationBars["Import JSON File"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["coach.import.choose_file"].exists)
        XCTAssertFalse(app.textViews["coach.import.paste"].exists, "The file route should begin with the file chooser, not an empty paste editor.")
    }

    func testPromptContainsExecutablePrescriptionsAndAnExplicitReturnStep() {
        let app = launch()
        defer { app.terminate() }
        tap(app.buttons["coach.add_plan"], in: app)
        tap(app.buttons["coach.add_plan.prompt"], in: app)
        tap(app.buttons["coach.prompt.preview"], in: app)
        let content = app.staticTexts["coach.prompt.content"]
        reveal(content, in: app, requiresHitTarget: false)
        XCTAssertTrue(content.exists)
        let prompt = content.label
        XCTAssertTrue(prompt.contains("EVERY set"))
        XCTAssertTrue(prompt.contains("sessionTemplates alone do not schedule anything"))
        XCTAssertTrue(prompt.contains("120 and 60 seconds"))
        XCTAssertTrue(prompt.contains("COMPLETE JSON SCHEMA"))
        XCTAssertTrue(prompt.contains("pace-and-plates.coach-program"))
        XCTAssertFalse(prompt.contains("PERSONAL CONTEXT I CHOSE TO INCLUDE"), "Personal context is opt-in.")
        XCTAssertFalse(prompt.contains("proposed implementation specification"), "Copy instructions should target program generation, not app implementation.")
        app.buttons["coach.prompt.copy"].tap()
        XCTAssertEqual(app.buttons["coach.prompt.copy"].label, "Copied")
        tap(app.buttons["coach.prompt.paste_reply"], in: app)
        XCTAssertTrue(app.navigationBars["Paste Program JSON"].waitForExistence(timeout: 5))
    }

    /// Prerequisite: copy scripts/fixtures/Coach Import Test.json into the isolated
    /// Simulator's Files > On My iPhone/iPad. This test uses the actual system picker.
    /// It reports a skip if the fixture is not present; a skip is not import coverage.
    func testNativeJSONFileProducesReviewedStrengthAndRunSchedule() throws {
        let app = launch()
        defer { app.terminate() }
        tap(app.buttons["coach.add_plan"], in: app)
        tap(app.buttons["coach.add_plan.file"], in: app)
        tap(app.buttons["coach.import.choose_file"], in: app)
        let filename = ProcessInfo.processInfo.environment["COACH_IMPORT_FIXTURE_FILENAME"] ?? "Coach Import Test.json"
        try selectDocument(named: filename, in: app)
        guard app.navigationBars["Review Program"].waitForExistence(timeout: 15) else {
            let error = app.staticTexts["coach.import.error"]
            XCTFail(error.exists ? error.label : "Files closed but Coach did not open the program for review.")
            return
        }
        XCTAssertTrue(app.staticTexts["File Import Test Plan"].exists)
        reveal(app.staticTexts["1 planned strength workout"], in: app)
        XCTAssertTrue(app.staticTexts["1 planned strength workout"].exists)
        XCTAssertTrue(app.staticTexts["1 planned run"].exists)
        XCTAssertFalse(app.buttons["coach.plan.activate"].isEnabled, "An unknown exercise still requires explicit mapping review.")
        let custom = app.switches["Create the reviewed custom exercises"]
        reveal(custom, in: app)
        custom.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(custom.value as? String, "1", "Creating custom exercises must be explicitly enabled before activation")
        let start = app.buttons["coach.plan.activate"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: start)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        start.tap()
        XCTAssertTrue(app.navigationBars["Program Saved"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["1 planned strength workout"].exists)
        XCTAssertTrue(app.staticTexts["1 planned run"].exists)
        tap(app.buttons["coach.plan.open_saved"], in: app)
        XCTAssertTrue(app.navigationBars["Your Plan"].waitForExistence(timeout: 5))
        let lift = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "coach.today.session.", "Import Test Lift")).firstMatch
        let run = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "coach.today.session.", "Import Test Run")).firstMatch
        reveal(lift, in: app)
        XCTAssertTrue(lift.exists)
        let liftID = String(lift.identifier.dropFirst("coach.today.session.".count))
        reveal(run, in: app)
        XCTAssertTrue(run.exists, "The file must produce separate, navigable workout and run occurrences.")
        let runID = String(run.identifier.dropFirst("coach.today.session.".count))
        XCTAssertNotNil(UUID(uuidString: liftID)); XCTAssertNotNil(UUID(uuidString: runID))
        XCTAssertNotEqual(liftID, runID)
        selectTab("Workouts", in: app)
        reveal(app.buttons["workouts.planned.session.\(liftID)"], in: app)
        tap(app.buttons["workouts.planned.all"], in: app)
        XCTAssertTrue(app.buttons["workouts.planned.session.\(liftID)"].waitForExistence(timeout: 5))
        selectTab("Runs", in: app)
        reveal(app.buttons["runs.planned.session.\(runID)"], in: app)
        tap(app.buttons["runs.planned.all"], in: app)
        XCTAssertTrue(app.buttons["runs.planned.session.\(runID)"].waitForExistence(timeout: 5), "Both tabs must reuse the exact imported occurrence IDs, including their full lists.")
        selectTab("Coach", in: app)
        tap(app.buttons["Plan options"], in: app)
        tap(app.buttons["Delete Program"], in: app)
        let sheet = app.sheets.firstMatch
        let popover = app.popovers.firstMatch
        if sheet.waitForExistence(timeout: 2) { sheet.buttons["Delete Program"].tap() }
        else {
            XCTAssertTrue(popover.waitForExistence(timeout: 3))
            popover.buttons["Delete Program"].tap()
        }
        XCTAssertTrue(app.navigationBars["Program Saved"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "coach.plan.saved_unavailable").firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["coach.plan.open_saved"].exists, "Returning after deletion must not retain a stale link to the deleted model.")
    }

    private func selectDocument(named filename: String, in app: XCUIApplication) throws {
        let picker = app.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), "The system document picker did not open.")
        XCTAssertTrue(picker.waitToSettle(), "The system document picker did not finish opening.")

        let stem = (filename as NSString).deletingPathExtension
        let name = NSPredicate(format: "label == %@ OR label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                               filename, stem, filename + ",", stem + ",")
        let cell = app.cells.matching(name).firstMatch
        if !cell.waitForExistence(timeout: 3) {
            // A regular-width iPad already shows the Locations sidebar. Phones start in Recents.
            let local = app.descendants(matching: .any).matching(
                NSPredicate(format: "label IN %@", ["On My iPhone", "On My iPad"])
            ).firstMatch
            if !local.exists {
                let browse = app.buttons["Browse"].firstMatch
                XCTAssertTrue(browse.waitForExistence(timeout: 5), "Files did not expose Browse or local storage.")
                browse.tap()
            }
            if !cell.waitForExistence(timeout: 2), local.waitForExistence(timeout: 3) {
                local.tap()
            }
        }
        guard cell.waitForExistence(timeout: 5) else {
            if app.staticTexts.matching(name).firstMatch.exists {
                XCTFail("The fixture is visible but has no selectable document cell.")
                return
            }
            throw XCTSkip("Seed \(filename) in the isolated Simulator's On My iPhone/iPad Files storage.")
        }
        XCTAssertTrue(cell.wait(for: \.isEnabled, toEqual: true, timeout: 5), "Files rejected the document type.")
        XCTAssertTrue(cell.wait(for: \.isHittable, toEqual: true, timeout: 5), "The document is not reachable.")
        cell.tap()

        // A first tap can leave Files showing the selection. Never tap again after dismissal.
        if !picker.waitForNonExistence(timeout: 3), cell.exists, cell.isHittable {
            let open = app.buttons["Open"].firstMatch
            if cell.isSelected && open.exists && open.isEnabled && open.isHittable {
                open.tap()
            } else if !cell.isSelected {
                let icon = cell.images.firstMatch
                if icon.exists && icon.isHittable && cell.frame.contains(icon.frame) {
                    print("Files still showed the unselected fixture. Selecting its visible icon.")
                    icon.tap()
                }
            }
        }
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "Files did not finish selecting the JSON document.")
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["UITEST_MODE"] = "1"
        app.launchEnvironment["UITEST_RESET_STATE"] = "1"
        app.launchEnvironment["UITEST_START_TAB"] = "ai"
        app.launch()
        return app
    }
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app); element.tap()
    }
    private func selectTab(_ title: String, in app: XCUIApplication) {
        let bottom = app.tabBars.buttons[title]
        let tab = bottom.exists ? bottom : app.buttons[title].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5)); tab.tap()
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, requiresHitTarget: Bool = true) {
        if !element.exists { _ = element.waitForExistence(timeout: 3) }
        for _ in 0..<12 {
            let window = app.windows.firstMatch.exists ? app.windows.firstMatch.frame : app.frame
            let footerIDs = ["coach.plan.activate", "coach.plan.save_draft", "coach.plan.next_step", "coach.import.review", "coach.prompt.copy"]
            let pinnedTop = footerIDs.compactMap { identifier -> CGFloat? in
                let control = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
                guard control.exists else { return nil }
                let frame = control.frame
                return frame.minY > window.midY && frame.intersects(window) ? frame.minY : nil
            }.min() ?? window.maxY
            let navigationBottom = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : window.minY
            // SwiftUI may report a switch as hittable while its thumb is covered by the footer.
            let switchVisible = !element.exists || element.elementType != .switch || (element.frame.midY > navigationBottom + 12 && element.frame.midY < pinnedTop - 12)
            if element.exists, !requiresHitTarget || (element.isHittable && element.frame.intersects(window) && switchVisible) { return }
            let collection = app.collectionViews.firstMatch
            let scroller = collection.exists ? collection : app.scrollViews.firstMatch
            guard scroller.exists else { break }
            let bounds = scroller.frame.intersection(window)
            // The central part of the visible form avoids system window edges and pinned actions.
            let origin = scroller.coordinate(withNormalizedOffset: .zero)
            let x = bounds.minX + 32 - scroller.frame.minX
            let top = bounds.minY + 36 - scroller.frame.minY
            let bottom = min(bounds.minY + bounds.height * 0.65, pinnedTop - 24) - scroller.frame.minY
            guard bottom > top + 30 else { break }
            let towardTop = element.exists && element.frame.maxY < bounds.minY
            origin.withOffset(CGVector(dx: x, dy: towardTop ? top : bottom))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: towardTop ? bottom : top)))
        }
        XCTFail("Expected reachable import control: \(element)\n\(app.debugDescription)")
    }
}
