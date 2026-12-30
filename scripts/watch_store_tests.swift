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

        let pendingID = blocked.unsyncedWorkouts[0].id
        let draftID = blocked.activeWorkout!.id
        let initialCount = blocked.activeWorkout!.sets.count
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            check(!blocked.deleteCompletedWorkout(id: pendingID) && blocked.storageError != nil,
                  "failed history deletion must not authorize transfer cancellation")
            check(blocked.unsyncedWorkouts.contains { $0.id == pendingID }, "failed deletion keeps the pending workout")
            check(!blocked.discardActiveWorkout() && blocked.activeWorkout?.id == draftID,
                  "failed discard keeps the draft open")
            blocked.addSet(toExercise: 0)
        }
        blocked.applyCompanionContext(WatchCompanionContext())
        check(blocked.storageError != nil && reopen().activeWorkout?.sets.count == initialCount,
              "a successful phone update cannot hide unsaved sets")
        blocked.retryStorageIfNeeded()
        let afterRetry = reopen()
        check(blocked.storageError == nil && afterRetry.activeWorkout?.sets.count == initialCount + 1
              && afterRetry.unsyncedWorkouts.contains { $0.id == pendingID },
              "a foreground retry saves the latest edit without replaying failed deletions")
        check(blocked.deleteCompletedWorkout(id: pendingID) && blocked.discardActiveWorkout(), "deletions can be retried")
        let retried = reopen()
        check(retried.activeWorkout == nil && retried.pendingSyncCount == 50
              && !retried.completedWorkouts.contains { $0.id == pendingID }, "retried deletions survive relaunch")

        // The newer workout arrives first while the older one is still queued.
        let now = Date()
        let older = WatchWorkoutPayload(title: "Earlier", startedAt: now.addingTimeInterval(-3600),
                                        endedAt: now.addingTimeInterval(-3300),
                                        sets: [WatchSetPayload(exerciseName: "Bench Press", weight: 80)])
        let newer = WatchWorkoutPayload(title: "Later", startedAt: now.addingTimeInterval(-1200),
                                        endedAt: now.addingTimeInterval(-900),
                                        sets: [WatchSetPayload(exerciseName: "Bench Press", weight: 125)])
        try disk.save([WatchStoredWorkout(payload: newer), WatchStoredWorkout(payload: older)], to: .completedWorkouts)
        let outOfOrder = reopen()
        outOfOrder.markSynced(workoutIDs: [newer.id], at: now.addingTimeInterval(-60))
        outOfOrder.applyCompanionContext(WatchCompanionContext(updatedAt: now, recentExercises: [
            WatchExerciseSummary(name: "Bench Press", muscleGroup: "Chest", lastWeight: 125)
        ]))
        let next = reopen()
        next.startQuickWorkout()
        next.addExercise(name: "Bench Press")
        check(next.activeWorkout?.sets.first?.weight == 125 && next.unsyncedWorkouts.map(\.id) == [older.id],
              "an older queued workout must not replace the latest synced weight")

        try disk.save([finished], to: .completedWorkouts)
        try disk.save(draft, to: .activeWorkout)
        let interrupted: WatchWorkoutStore
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            interrupted = reopen()
            check(interrupted.activeWorkout == nil && interrupted.storageError != nil,
                  "a completed workout hides its draft even if cleanup failed")
        }
        check(interrupted.deleteCompletedWorkout(id: finished.id) && reopen().activeWorkout == nil,
              "deleting an interrupted finish cannot resurrect its draft")
        print("Watch store: \(checks) checks passed")
    }
}
