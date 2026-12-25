import XCTest

extension XCUIApplication {
    /// The form in front. On iPad a sheet is a floating card, and the page behind it stays in the tree.
    /// Query order does not say which is in front, but the card is always the narrower one.
    /// SwiftUI forms are collection views, so prefer those over scroll views from the page behind.
    var frontScroller: XCUIElement? {
        func usable(_ query: XCUIElementQuery) -> XCUIElement? {
            let candidates = query.allElementsBoundByIndex.map { ($0, $0.frame) }
                .filter { $0.1.width > 50 && $0.1.height > 50 && $0.1.intersects(frame) }
            guard let narrowest = candidates.map(\.1.width).min() else { return nil }
            return candidates.last { $0.1.width == narrowest }?.0
        }
        return usable(collectionViews) ?? usable(scrollViews)
    }
}

extension XCUIElement {
    /// On iPad the number pad is a popover, and iPadOS uses the first tap outside it to close it.
    func tapPastNumberPad(at offset: CGVector? = nil, until isDone: @escaping () -> Bool) {
        func tapOnce() {
            if let offset { coordinate(withNormalizedOffset: offset).tap() } else { tap() }
        }
        tapOnce()
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in isDone() }, object: nil)
        if XCTWaiter.wait(for: [done], timeout: 2) != .completed, exists { tapOnce() }
    }

    /// Drags between two screen positions, staying clear of both ends. iPadOS treats a drag that starts
    /// near a window's edge as a resize, and the smaller window then carries over to later tests.
    func scrollForm(from top: CGFloat, to bottom: CGFloat, towardTop: Bool) {
        let inset = (bottom - top) * 0.2
        let origin = coordinate(withNormalizedOffset: .zero)
        let upper = origin.withOffset(CGVector(dx: 35, dy: top + inset - frame.minY))
        let lower = origin.withOffset(CGVector(dx: 35, dy: bottom - inset - frame.minY))
        (towardTop ? upper : lower).press(forDuration: 0.05, thenDragTo: towardTop ? lower : upper)
    }
}
