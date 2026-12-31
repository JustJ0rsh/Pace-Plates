import UIKit
import XCTest

extension XCUIApplication {
    /// The lowest point a scrolling drag may start from. On iPad the bottom corners of
    /// the window resize it, and the app then reopens at that size for every later test.
    var lowestDragStart: CGFloat {
        frame.maxY - (UIDevice.current.userInterfaceIdiom == .pad ? 80 : 0)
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
