import SwiftUI

@main
struct PacePlatesWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: WatchWorkoutStore
    @State private var client: WatchSessionClient
    @State private var restTimer: WatchRestTimer

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--watch-uitest-reset") {
            try? FileManager.default.removeItem(at: WatchWorkoutStorage.standard.directory)
            let defaults = UserDefaults.standard
            for key in ["watch.unitOverride", "watch.unitOverrideBaseline", "watch.fineWeightStep", "watch.restAutoStart", "watch.restDuration", "watch.restStartedAt", "watch.restEndDate"] {
                defaults.removeObject(forKey: key)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--watch-uitest-draft") {
            let draft = WatchActiveWorkout(
                title: "Upper Body", startedAt: Date().addingTimeInterval(-1470),
                sets: [
                    WatchSetPayload(exerciseName: "Bench Press", muscleGroup: "Chest", reps: 8, weight: 135),
                    WatchSetPayload(exerciseName: "Bench Press", muscleGroup: "Chest", setNumber: 2, reps: 8, weight: 145),
                    WatchSetPayload(exerciseName: "Barbell Rows", muscleGroup: "Back", exerciseOrder: 1, reps: 10, weight: 115),
                    WatchSetPayload(exerciseName: "Barbell Rows", muscleGroup: "Back", exerciseOrder: 1, setNumber: 2, reps: 10, weight: 115)
                ]
            )
            try? WatchWorkoutStorage.standard.save(draft, to: .activeWorkout)
        }
        if ProcessInfo.processInfo.arguments.contains("--watch-uitest-rest") {
            UserDefaults.standard.set(Date(), forKey: "watch.restStartedAt")
            UserDefaults.standard.set(Date().addingTimeInterval(90), forKey: "watch.restEndDate")
        }
        if ProcessInfo.processInfo.arguments.contains("--watch-uitest-template") {
            let template = WatchTemplateSummary(title: "Upper Body Strength Day", exercises: [
                WatchTemplateExerciseSummary(name: "Bench Press", muscleGroup: "Chest", order: 0,
                                             sets: 2, reps: 8, suggestedWeight: 61.25, weightUnit: "kg"),
                WatchTemplateExerciseSummary(name: "Barbell Rows", muscleGroup: "Back", order: 1,
                                             sets: 2, reps: 10, suggestedWeight: 115)
            ])
            let context = WatchCompanionContext(templates: [template], recentExercises: [
                WatchExerciseSummary(name: "Bench Press", muscleGroup: "Chest", lastWeight: 125)
            ])
            try? WatchWorkoutStorage.standard.save(context, to: .companionContext)
        }
        #endif
        _restTimer = State(initialValue: WatchRestTimer())
        let store = WatchWorkoutStore()
        let client = WatchSessionClient(store: store)
        store.onWorkoutFinished = { [weak client] in client?.pushWorkout($0) }
        _store = State(initialValue: store)
        _client = State(initialValue: client)
        client.start()
    }

    var body: some Scene {
        WindowGroup {
            if store.needsStorageRetry {
                VStack {
                    Text(store.storageError ?? "Workouts unavailable")
                    Button("Retry") {
                        store.retryStorageIfNeeded()
                        client.appDidBecomeActive()
                    }
                }
            } else {
                WatchHomeView()
                    .environment(store)
                    .environment(client)
                    .environment(restTimer)
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                store.retryStorageIfNeeded()
                client.appDidBecomeActive()
            }
        }
        .backgroundTask(.watchConnectivity) { [client] in
            await client.finishBackgroundDelivery()
        }
    }
}
