#if DEBUG
import Foundation

enum CloudVerificationEvidence {
    static func matches(_ records: [(String, UUID)], expected: [String: UUID]) -> Bool {
        var remaining = expected
        for (name, id) in records {
            guard remaining.removeValue(forKey: name) == id else { return false }
        }
        return remaining.isEmpty
    }

    /// A fresh download may contain unrelated history, but each source ID must match exactly.
    static func sourceCounts(_ expected: [UUID: Int], in downloaded: [UUID: Int])
        -> (present: [UUID: Int], missing: Int, excess: Int) {
        var present: [UUID: Int] = [:]
        var missing = 0, excess = 0
        for (id, required) in expected {
            let found = downloaded[id] ?? 0
            missing += max(0, required - found)
            excess += max(0, found - required)
            if found > 0 { present[id] = found }
        }
        return (present, missing, excess)
    }
}
#endif
