import XCTest

/// Uses real onboarding decisions and Security APIs, but only a UUID-scoped
/// synthetic Keychain service and the app's existing isolated local test store.
@MainActor
final class NaturalOnboardingUITests: XCTestCase {
    private var testApp: XCUIApplication?

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        #else
        throw XCTSkip("Natural profile isolation requires a simulator.")
        #endif
    }

    override func tearDownWithError() throws {
        guard let app = testApp else { return }
        app.terminate()
        app.launchEnvironment["UITEST_FIXTURE"] = "profile_reinstall_checks"
        app.launchEnvironment["UITEST_PROFILE_PHASE"] = "cleanup"
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launch()
        defer { app.terminate() }
        let result = app.staticTexts["profile.lifecycle.result"]
        XCTAssertTrue(result.wait(for: \.label, toEqual: "Synthetic profile removed", timeout: 15))
    }

    override func record(_ issue: XCTIssue) {
        attachScreenshot("Natural onboarding failure")
        super.record(issue)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "UITEST_MODE": "1",
            "UITEST_COACH_DISK": "1",
            "UITEST_RESET_STATE": "1",
            "UITEST_NATURAL_PROFILE": "1",
            "UITEST_PROFILE_SCOPE": UUID().uuidString,
            "UITEST_START_TAB": "home"
        ]
        testApp = app
        app.launchArguments = ["-ui_testing"]
        app.launch()
        XCTAssertTrue(app.buttons["Skip Setup"].waitForExistence(timeout: 15), app.debugDescription)
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        // XCTest can mark a row behind the pinned action buttons as hittable.
        let footer = app.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "Save & Start"])).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        // A windowed iPad sheet can start well below the top of the display.
        let window = app.windows.firstMatch
        let top = window.frame.minY + 80
        let bottom = footer.frame.minY - 38
        // Start in the form's leading margin so menu pickers cannot capture the drag.
        // Stay inside the centered sheet when the window is wider than the form.
        let origin = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: max(28, window.frame.width / 2 - 260), dy: 0))
        for _ in 0..<10 {
            let y = element.exists ? element.frame.midY : .infinity
            if y > top && y < bottom && element.isHittable { return }
            let lower = origin.withOffset(CGVector(dx: 0, dy: bottom - window.frame.minY - 20))
            let upper = origin.withOffset(CGVector(dx: 0, dy: max(90, bottom - window.frame.minY - 200)))
            let (start, end) = y <= top ? (upper, lower) : (lower, upper)
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("Could not reveal \(element) above the onboarding actions")
    }

    private func assertHome(_ app: XCUIApplication) {
        let home = app.buttons["home.quickActions.startWorkout"]
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["Skip Setup"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Optional integrations must stay inert")
    }

    private func assertProfile(_ expected: String, in app: XCUIApplication) {
        let status = app.staticTexts["readiness.syntheticProfile"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(status.label, expected)
        let evidence = XCTAttachment(string: status.label)
        evidence.name = "Synthetic Keychain readback"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    private func assertEmptyProfileAcrossRelaunch(_ app: XCUIApplication) {
        let emptyProfile = "keychain=missing;defaultsCleared=true;age=0;height=0.0;target=0.0;sex="
        assertHome(app)
        assertProfile(emptyProfile, in: app)
        app.terminate()
        app.launchEnvironment["UITEST_RESET_STATE"] = "0"
        app.launch()
        assertHome(app)
        assertProfile(emptyProfile, in: app)
    }

    func testSkippedEmptyProfileNaturallyStaysDismissedAfterRelaunch() {
        let app = launch()
        defer { app.terminate() }
        app.buttons["Skip Setup"].tap()
        assertEmptyProfileAcrossRelaunch(app)
    }

    func testBlankOptionalProfileNaturallyStaysDismissedAfterRelaunch() {
        let app = launch()
        defer { app.terminate() }
        chooseFocus(in: app)
        app.buttons["Save & Start"].tap()
        assertEmptyProfileAcrossRelaunch(app)
    }

    func testEnteredProfileSurvivesKeychainRelaunchAndSuppressesOnboardingWithoutFlags() {
        let app = launch()
        defer { app.terminate() }
        chooseFocus(in: app)

        let age = app.textFields["Age, optional"]
        reveal(age, in: app)
        age.tap()
        age.typeText("37")
        XCTAssertEqual(age.value as? String, "37")
        let next = app.buttons["Next field"]
        let previous = app.buttons["Previous field"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(age.frame.maxY, next.frame.minY, "The active age field must clear the keyboard controls")
        XCTAssertFalse(previous.isEnabled)
        next.tapPastNumberPad { previous.isEnabled }
        XCTAssertTrue(previous.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(next.isEnabled)
        previous.tapPastNumberPad { next.isEnabled }
        XCTAssertTrue(next.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.buttons["keyboard.dismiss"].tapPastNumberPad { !app.buttons["keyboard.dismiss"].exists }
        XCTAssertTrue(next.waitForNonExistence(timeout: 5))

        let height = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Height, optional")).firstMatch
        reveal(height, in: app)
        height.tap()
        let saveHeight = app.navigationBars["Height"].buttons["Save"]
        XCTAssertTrue(saveHeight.waitForExistence(timeout: 5), app.debugDescription)
        // Choosing the visible 5 ft 8 in default is an explicit profile entry.
        saveHeight.tap()

        let goal = app.textFields["Goal weight, optional"]
        reveal(goal, in: app)
        goal.tap()
        goal.typeText("165")
        XCTAssertEqual(goal.value as? String, "165")
        app.buttons["keyboard.dismiss"].tapPastNumberPad { !app.buttons["keyboard.dismiss"].exists }
        app.buttons["Save & Start"].tap()

        assertHome(app)
        let expected = "keychain=true;defaultsCleared=true;age=37;height=68.0;target=165.0;sex="
        assertProfile(expected, in: app)
        app.terminate()
        // Reset only this disposable app's defaults/store, retaining this test's
        // synthetic Keychain item. A fresh profile read must drive onboarding.
        app.launchEnvironment["UITEST_RESET_STATE"] = "1"
        app.launch()
        assertHome(app)
        assertProfile(expected, in: app)
    }

    private func chooseFocus(in app: XCUIApplication) {
        let focus = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Build strength")).firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 10), app.debugDescription)
        reveal(focus, in: app)
        focus.tap()
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        next.tap()
        XCTAssertTrue(app.buttons["Save & Start"].waitForExistence(timeout: 10), app.debugDescription)
    }
}
