import XCTest

// XCTest's own waits sleep for about a second before their first check, even when
// the element is already on screen. These same-named versions check straight away
// and then every 50 ms, with the same timeouts and results.
extension XCUIElement {
    @nonobjc func waitForExistence(timeout: TimeInterval) -> Bool {
        poll(timeout: timeout) { exists }
    }

    @nonobjc func waitForNonExistence(timeout: TimeInterval) -> Bool {
        poll(timeout: timeout) { !exists }
    }
}

/// Use in place of an `XCTNSPredicateExpectation`, which also checks once a second.
func poll(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        guard Date() < deadline else { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    return true
}
