import UIKit
import XCTest

extension XCUIApplication {
    /// The lowest point a scrolling drag may start from. On iPad the bottom corners of
    /// the window resize it, and the app then reopens at that size for every later test.
    var lowestDragStart: CGFloat {
        frame.maxY - (UIDevice.current.userInterfaceIdiom == .pad ? 80 : 0)
    }
}

extension XCUIElement {
    /// XCTest types like a hardware keyboard. At the next tap iPadOS then shows or hides the
    /// on-screen keyboard, sheets move, and that tap misses. This spends that tap on the field.
    func typeTextAndSettle(_ text: String) {
        typeText(text)
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        tap()
        _ = waitToSettle(for: 0.5)
        // That tap can also open the text menu, which covers the next field. Another tap closes it.
        let menu = XCUIApplication().descendants(matching: .any)["Select All"].firstMatch
        if menu.exists {
            tap()
            _ = menu.waitForNonExistence(timeout: 3)
        }
    }

    /// Taps a check-in's Save button. A focused field can close the keyboard at this tap, which
    /// moves an iPad sheet out from under it. Saving twice changes nothing.
    func tapToSaveCheckIn(in app: XCUIApplication) {
        tap()
        guard UIDevice.current.userInterfaceIdiom == .pad,
              !app.staticTexts["coach.checkin.saved"].waitForExistence(timeout: 2) else { return }
        _ = waitToSettle(for: 0.5)
        tap()
    }
}

extension [XCUIElement] {
    /// The scroll view in front. On iPad the page behind a sheet stays in the list, and
    /// the sheet is the narrower one.
    func front(in app: XCUIApplication) -> XCUIElement? {
        let width = app.frame.width
        return last { $0.frame.width < width * 0.9 } ?? last
    }
}
