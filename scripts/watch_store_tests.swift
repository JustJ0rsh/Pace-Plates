import Foundation

// Only the physical haptic feedback is substituted for host-side disk tests.
enum WatchHaptics {
    enum Event { case click, success, failure, start }
    static func play(_ event: Event) {}
}

@main
struct WatchStoreChecks {
    @MainActor static func main() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let disk = WatchWorkoutStorage(directory: folder)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }
        func reopen() -> WatchWorkoutStore { WatchWorkoutStore(storage: disk, defaults: defaults) }

        let store = reopen()
        store.startQuickWorkout()
        store.addExercise(name: "Bench Press")
        let draft = store.activeWorkout!
        check(reopen().activeWorkout?.sets == draft.sets, "draft persists after an edit")
        let finished = store.finishWorkout()!
        try disk.save(draft, to: .activeWorkout)
        var sending = finished
        sending.syncStatus = .syncing
        try disk.save([sending], to: .completedWorkouts)
        let recovered = reopen()
        check(recovered.activeWorkout == nil, "crash between commit and draft removal")
        check(recovered.unsyncedWorkouts.first?.syncStatus == .pendingSync, "recover interrupted send")
        check(recovered.markSynced(workoutIDs: [finished.id]) == 1, "first receipt")
        check(recovered.markSynced(workoutIDs: [finished.id]) == 0, "redelivery")
        recovered.markPending(workoutID: finished.id)
        check(reopen().pendingSyncCount == 0, "late error must not undo receipt")

        for _ in 0..<51 {
            recovered.startQuickWorkout()
            recovered.addExercise(name: "Bench Press")
            recovered.finishWorkout()
        }
        let offline = reopen()
        check(offline.pendingSyncCount == 51, "never trim unsent workouts")
        check(offline.completedWorkouts.count == 51, "old synced history can be pruned")
        let item = WatchTemplateExerciseSummary(name: "Bench Press", order: 0, sets: 2, reps: 6,
                                                suggestedWeight: 100, weightUnit: "kg")
        let user = WatchTemplateSummary(title: "Mine", exercises: [item])
        offline.startWorkout(from: user)
        check(offline.activeWorkout?.sets.first?.weight == 220.5, "explicit kg beats history in lbs")
        check(offline.activeWorkout?.completedSetCount == 0, "template begins unchecked")
        var builtin = user
        builtin.isBuiltIn = true
        offline.startWorkout(from: builtin)
        check(offline.activeWorkout?.sets.first?.weight == 135, "starter prefers local last weight")
        var inferred = user
        inferred.exercises[0].usesRecentWeight = true
        offline.startWorkout(from: inferred)
        check(offline.activeWorkout?.sets.first?.weight == 135, "inferred weight must not override later Watch sets")
        offline.togglePreferredWeightUnit()
        offline.startWorkout(from: builtin)
        check(offline.activeWorkout?.sets.first?.weight == 61, "prefill converts to kg")
        check(reopen().preferredWeightUnit == "kg", "unit preference survives relaunch")

        let history = folder.appendingPathComponent(WatchWorkoutStorage.File.completedWorkouts.rawValue)
        let backup = folder.appendingPathComponent("saved")
        try FileManager.default.moveItem(at: history, to: backup)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        check(offline.finishWorkout() == nil && offline.activeWorkout != nil, "failed commit retains draft")
        let blocked = reopen()
        check(blocked.needsStorageRetry, "read failure must not become empty history")
        try FileManager.default.removeItem(at: history)
        try FileManager.default.moveItem(at: backup, to: history)
        blocked.retryStorageIfNeeded()
        check(!blocked.needsStorageRetry && blocked.pendingSyncCount == 51, "retry restores queue")
        check(blocked.activeWorkout?.id == offline.activeWorkout?.id, "retry restores draft")
        print("Watch store: \(checks) checks passed")
    }
}
