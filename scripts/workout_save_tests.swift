import Foundation

@main
struct WorkoutSaveTests {
    @MainActor
    static func main() {
        enum Failure: Error { case diskFull }
        let draftID = UUID()
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            checks += 1
        }
        for trigger in [WorkoutSaveBoundary.Trigger.finish, .done, .dismissal] {
            let boundary = WorkoutSaveBoundary()
            var records: [UUID] = []
            check(boundary.save(trigger, persist: { records.append(draftID) }, onFailure: { _ in fatalError() }), "close saves")
            check(records == [draftID], "close invokes the save callback once")
            check(boundary.save(.dismissal, persist: { records.append(draftID) }, onFailure: { _ in fatalError() }), "duplicate callback succeeds")
            check(records.count == 1, "duplicate callback does not duplicate records")
            check(boundary.claimMaintenance(), "maintenance available after successful save")
            check(!boundary.claimMaintenance(), "maintenance happens once")
            boundary.beginPresentation()
            check(boundary.save(.done, persist: { records.append(draftID) }, onFailure: { _ in fatalError() }), "reopened editor saves again")
            check(records.count == 2, "new presentation is not suppressed")
        }
        let boundary = WorkoutSaveBoundary()
        var errors = 0
        var records: [UUID] = []
        check(!boundary.save(.finish, persist: { throw Failure.diskFull }, onFailure: { _ in errors += 1 }), "failure prevents close")
        check(errors == 1, "failure is surfaced")
        check(!boundary.claimMaintenance(), "failed saves cannot delete or report workouts")
        check(boundary.save(.done, persist: { records.append(draftID) }, onFailure: { _ in fatalError() }), "failure stays retryable")
        check(records == [draftID], "retry invokes the save callback once")
        let reentrant = WorkoutSaveBoundary()
        var writes = 0
        check(reentrant.save(.finish, persist: {
            writes += 1
            check(!reentrant.save(.dismissal, persist: { writes += 1 }, onFailure: { _ in fatalError() }), "in-flight callback blocked")
        }, onFailure: { _ in fatalError() }), "outer save completes")
        check(writes == 1, "reentrant callback cannot duplicate records")
        final class HeldDraft {
            let id: UUID
            init(_ id: UUID) { self.id = id }
        }
        let store = WorkoutSaveRecoveryStore()
        let firstID = UUID(), secondID = UUID()
        var held: HeldDraft? = HeldDraft(draftID)
        let currentDraft = { [weak held] in held }
        var maySave = false
        var recovered: UUID?
        var first: WorkoutSaveRecovery? = WorkoutSaveRecovery(id: firstID, title: "First", message: "Disk full") { [retained = held!] in
            guard maySave else { return false }
            recovered = retained.id
            return true
        }
        store.enqueue(first!)
        first = nil
        held = nil
        check(store.pending.count == 1, "pending recovery survives release of the editor")
        check(currentDraft() != nil, "store keeps the draft alive after editor release")
        store.enqueue(WorkoutSaveRecovery(id: secondID, title: "Second", message: "Validation failed") { false })
        check(store.pending.count == 2, "multiple failed drafts coexist")
        check(!store.retry(id: firstID), "retry failure reported")
        check(store.pending.count == 2, "retry failure removes nothing")
        check(currentDraft()?.id == draftID, "failed retry retains the original draft")
        // Retrying may synchronously publish another failure for the same draft.
        store.enqueue(WorkoutSaveRecovery(id: secondID, title: "Second", message: "Still invalid") {
            store.enqueue(WorkoutSaveRecovery(id: secondID, title: "Second", message: "Still invalid") { false })
            return false
        })
        check(store.pending.count == 2, "repeated notification replaces only matching draft")
        check(!store.retry(id: secondID), "nested notification retry remains failed")
        check(store.pending.count == 2, "nested notification cannot duplicate queue entries")
        maySave = true
        check(store.retry(id: firstID), "successful retry reported")
        check(recovered == draftID, "successful retry uses the original draft")
        check(currentDraft() == nil, "successful recovery releases retained editor draft")
        check(store.pending.count == 1 && store.pending.first?.id == secondID, "success removes only saved draft")
        check(store.recovery(id: firstID) == nil, "saved recovery no longer pending")
        check(store.recovery(id: secondID)?.message == "Still invalid", "other draft remains available later")
        print("PASS: \(checks) workout save regression checks")
    }
}
