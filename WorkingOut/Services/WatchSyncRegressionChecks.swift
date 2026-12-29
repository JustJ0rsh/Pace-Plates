#if DEBUG
import Foundation
import SwiftData

@MainActor
enum WatchSyncRegressionChecks {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(
                domain: "WatchSyncRegressionChecks",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    static func run() throws {
        let controller = PersistenceController(inMemory: true, cloudKitMode: .none)
        let context = controller.container.mainContext
        try ExerciseLibrary.populateInitialExercises(context: context)
        try context.save()

        // 1. Wire codec round-trip + sanitization
        let startedAt = Date(timeIntervalSince1970: 1_798_390_000)
        let endedAt = startedAt.addingTimeInterval(2400)
        let workoutID = UUID()
        let rawPayload = WatchWorkoutPayload(
            id: workoutID,
            title: "  ",
            startedAt: startedAt,
            endedAt: endedAt,
            notes: "  Felt strong  ",
            sourceTemplateID: nil,
            sets: [
                WatchSetPayload(
                    exerciseName: "Bench Press",
                    muscleGroup: "Chest",
                    exerciseOrder: 0,
                    setNumber: 1,
                    reps: 8,
                    weight: 185,
                    weightUnit: "LBS",
                    isCompleted: true
                ),
                WatchSetPayload(
                    exerciseName: "Bench Press",
                    muscleGroup: "Chest",
                    exerciseOrder: 0,
                    setNumber: 2,
                    reps: 8,
                    weight: 195,
                    weightUnit: "lbs",
                    isCompleted: true
                ),
                WatchSetPayload(
                    exerciseName: "Custom Cable Fly",
                    muscleGroup: "Chest",
                    exerciseOrder: 1,
                    setNumber: 1,
                    reps: 12,
                    weight: 35,
                    weightUnit: "lbs",
                    isCompleted: true,
                    isIsolated: true
                ),
                WatchSetPayload(
                    exerciseName: "   ",
                    muscleGroup: "Other",
                    exerciseOrder: 2,
                    setNumber: 1,
                    reps: 5,
                    weight: 10,
                    weightUnit: "lbs",
                    isCompleted: true
                )
            ]
        )

        let encoded = try WatchWireCodec.encode(rawPayload, kind: .workoutPush)
        guard let decoded = WatchWireCodec.decode(WatchWorkoutPayload.self, from: encoded, expectedKind: .workoutPush) else {
            throw NSError(domain: "WatchSyncRegressionChecks", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to decode WatchWorkoutPayload"])
        }
        try require(decoded.id == workoutID, "decoded workout preserves UUID")

        // 2. First import succeeds and persists session + resolved exercises + custom exercise
        let firstResult = try WatchWorkoutImporter.importWorkout(decoded, into: context, fallbackUnit: "lbs")
        try require(firstResult == .imported(workoutID), "first watch import succeeds")

        let sessions = try context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == workoutID }))
        try require(sessions.count == 1, "exactly one WorkoutSession persisted")
        let session = sessions[0]
        try require(session.title == "Watch Workout", "blank title defaults to Watch Workout")
        try require(session.notes == "Felt strong", "notes trimmed cleanly")
        try require(session.executionStatusRaw == CoachExecutionStatus.completed.rawValue, "watch session marked completed")
        try require(session.completionProvenance == WatchSyncSchema.watchProvenance, "watch provenance recorded")
        try require(session.endedAt == endedAt, "endedAt preserved")
        try require(session.countsAsPerformedActivity, "watch workout counts as performed activity")
        try require((session.exerciseLogs ?? []).count == 3, "blank exercise set filtered out, 3 valid sets imported")

        let isolatedLog = (session.exerciseLogs ?? []).first { $0.exerciseName == "Custom Cable Fly" }
        try require(isolatedLog?.isIsolated == true && isolatedLog?.effectiveReps == 24, "isolated flag and effective reps preserved")
        try require(isolatedLog?.exerciseDefinition?.isUserDefined == true, "custom watch exercise creates user-defined ExerciseDefinition")

        let benchLogs = (session.exerciseLogs ?? []).filter { $0.exerciseName == "Bench Press" }
        try require(benchLogs.count == 2 && benchLogs.allSatisfy { $0.exerciseDefinition?.isUserDefined == false }, "catalog exercise resolves to built-in ExerciseDefinition")

        // 3. Re-importing same workout UUID is idempotent (no duplicate)
        let secondResult = try WatchWorkoutImporter.importWorkout(decoded, into: context, fallbackUnit: "lbs")
        try require(secondResult == .duplicate(workoutID), "duplicate watch import detected idempotently")
        let afterDuplicate = try context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == workoutID }))
        try require(afterDuplicate.count == 1, "no duplicate WorkoutSession created")

        // 4. Empty set workout skipped safely
        let emptyID = UUID()
        let emptyResult = try WatchWorkoutImporter.importWorkout(
            WatchWorkoutPayload(id: emptyID, title: "Empty", sets: []),
            into: context
        )
        try require(emptyResult == .skippedEmpty(emptyID), "empty watch workout skipped safely")

        // 5. Companion context includes templates + recent exercise weights + preserves unit provenance
        let kgWorkoutID = UUID()
        _ = try WatchWorkoutImporter.importWorkout(
            WatchWorkoutPayload(
                id: kgWorkoutID,
                title: "Metric Squat",
                startedAt: startedAt.addingTimeInterval(3600),
                endedAt: endedAt.addingTimeInterval(3600),
                sets: [
                    WatchSetPayload(
                        exerciseName: "Squats",
                        muscleGroup: "Legs",
                        exerciseOrder: 0,
                        setNumber: 1,
                        reps: 5,
                        weight: 60,
                        weightUnit: "kg",
                        isCompleted: true
                    )
                ]
            ),
            into: context,
            fallbackUnit: "lbs"
        )
        let template = WorkoutTemplate(title: "Upper A", isBuiltIn: false)
        let te = TemplateExercise(name: "Bench Press", order: 0, sets: 3, reps: 8, suggestedWeight: nil, weightUnit: "lbs")
        let teKg = TemplateExercise(name: "Squats", order: 1, sets: 3, reps: 5, suggestedWeight: nil, weightUnit: "lbs")
        te.template = template
        teKg.template = template
        template.exercises = [te, teKg]
        context.insert(template)
        context.insert(te)
        context.insert(teKg)
        try context.save()

        // 5b. Manual iPhone workout with isCompleted == false still populates Watch recents (P1 #5)
        let manualSession = WorkoutSession(
            date: startedAt.addingTimeInterval(7200),
            title: "Manual iPhone Session",
            executionStatus: .legacyRecorded
        )
        let manualLog = ExerciseLog(
            reps: 10,
            weight: 145,
            weightUnit: "lbs",
            setNumber: 1,
            exerciseName: "Barbell Rows",
            exerciseOrder: 0,
            isCompleted: false
        )
        manualLog.workoutSession = manualSession
        manualSession.exerciseLogs = [manualLog]
        context.insert(manualSession)
        context.insert(manualLog)
        try context.save()

        let companion = WatchWorkoutImporter.buildCompanionContext(context: context, preferredWeightUnit: "lbs")
        try require(companion.preferredWeightUnit == "lbs", "companion context carries weight unit")
        try require(companion.templates.first?.title == "Upper A", "user templates prioritized first")
        try require(companion.templates.first?.exercises.first?.suggestedWeight == 195, "template exercise inherits latest logged weight when suggestedWeight is nil")
        let squatTemplateEx = companion.templates.first?.exercises.first { $0.name == "Squats" }
        try require(squatTemplateEx?.suggestedWeight == 60 && squatTemplateEx?.weightUnit == "kg", "recent kg lift retains kg unit when template suggestedWeight is nil")
        try require(companion.recentExercises.contains { $0.name == "Bench Press" && $0.lastWeight == 195 && $0.lastReps == 8 }, "recent exercises include latest Bench Press set")
        try require(companion.recentExercises.contains { $0.name == "Barbell Rows" && $0.lastWeight == 145 && $0.lastReps == 10 }, "manual iPhone sets with isCompleted == false appear in Watch recents")

        // Verify all standard muscle groups (including Core, Cardio, Forearms) and Dips survive full catalog sync (P1 #3)
        let catalogGroups = Set(companion.catalogExercises.map(\.muscleGroup))
        for requiredGroup in ["Chest", "Back", "Legs", "Shoulders", "Biceps", "Triceps", "Forearms", "Core", "Cardio"] {
            try require(catalogGroups.contains(requiredGroup), "catalog sync includes \(requiredGroup) exercises")
        }
        try require(companion.catalogExercises.contains { $0.name == "Dips" }, "catalog sync retains Dips")

        let contextWire = try WatchWireCodec.encode(companion, kind: .companionContext)
        let contextBytes = (contextWire[WatchWireCodec.dataKey] as? Data)?.count ?? 0
        try require(contextBytes > 0 && contextBytes < 60_000, "companion context payload stays safely under WCSession 65KB limit (got \(contextBytes) bytes)")

        // 5c. Large library + 20 templates of 12 exercises stays under WCSession payload budget
        for tIdx in 0..<20 {
            let bigTemplate = WorkoutTemplate(title: "Heavy Template \(tIdx)", isBuiltIn: tIdx >= 10)
            var tExercises: [TemplateExercise] = []
            for eIdx in 0..<12 {
                let item = TemplateExercise(
                    name: "Exercise \(tIdx)-\(eIdx)",
                    order: eIdx,
                    sets: 4,
                    reps: 10,
                    suggestedWeight: 100,
                    weightUnit: "lbs"
                )
                item.template = bigTemplate
                context.insert(item)
                tExercises.append(item)
            }
            bigTemplate.exercises = tExercises
            context.insert(bigTemplate)
        }
        try context.save()
        let heavyContext = WatchWorkoutImporter.buildCompanionContext(context: context, preferredWeightUnit: "lbs")
        let heavyWire = try WatchWireCodec.encode(heavyContext, kind: .companionContext)
        let heavyBytes = (heavyWire[WatchWireCodec.dataKey] as? Data)?.count ?? 0
        try require(heavyBytes > 0 && heavyBytes <= 60_000, "large library companion context trimmed safely under 60KB (got \(heavyBytes) bytes)")
        let heavyGroups = Set(heavyContext.catalogExercises.map(\.muscleGroup))
        try require(heavyGroups.contains("Core") && heavyGroups.contains("Cardio"), "large library still keeps Core and Cardio")

        // An oversized newest template must not block smaller templates or all subsequent updates.
        template.title = String(repeating: "大", count: 25_000)
        template.createdDate = Date().addingTimeInterval(60)
        try context.save()
        let bounded = WatchWorkoutImporter.buildCompanionContext(context: context, preferredWeightUnit: "kg")
        let boundedWire = try WatchWireCodec.encode(bounded, kind: .companionContext)
        let plist = try PropertyListSerialization.data(fromPropertyList: boundedWire, format: .binary, options: 0)
        try require(plist.count <= 56_000 && !bounded.templates.isEmpty, "oversize template cannot block sync")
        try require(companion.templates.first?.exercises.first?.usesRecentWeight == true, "distinguish inferred and explicit weight")
        try require(companion.recentExercises.contains { $0.name == "Custom Cable Fly" && $0.isIsolated == true },
                    "per-side recents survive the phone round trip")

        let mixed = WatchWorkoutPayload(title: "Freeform", sets: [
            WatchSetPayload(exerciseName: "Bench Press", reps: 8, weight: 135),
            WatchSetPayload(exerciseName: "Bench Press", setNumber: 2, reps: 8, weight: 150, isCompleted: false),
            WatchSetPayload(exerciseName: "Hammer Curls", exerciseOrder: 1, reps: 10, weight: 20, weightUnit: "kg", isIsolated: true)
        ])
        _ = try WatchWorkoutImporter.importWorkout(mixed, into: context)
        let mixedID = mixed.id
        let imported = try context.fetch(FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == mixedID }))
        try require(imported.count == 1 && WorkoutStatistics.confirmedLogs(in: imported[0]).count == 2,
                    "freeform Watch sets require a check mark")
        for unit in ["kg", "lbs"] {
            let volume = WorkoutStatistics.volume(for: imported[0], unit: unit)
            try require(abs(volume - mixed.totalVolume(preferredUnit: unit)) < 0.1, "Watch and iPhone volume agree in \(unit)")
        }

        // Simulate process death before import, then after commit but before the receipt arrives.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("pending.json")
        let queue = WatchConnectivityManager(stagingFile: file)
        let queued = WatchWorkoutPayload(title: "Delayed", sets: [WatchSetPayload(exerciseName: "Dips")])
        queue.enqueueStagedWorkout(queued)
        queue.enqueueStagedWorkout(queued)
        let starting = PersistenceController(
            deferredHistoryForRegression: directory.appendingPathComponent("legacy.store"),
            ownershipRoot: directory
        ) { _ in CloudHistoryMissingRecordRepair.Report() }
        try require(queue.drainPendingImports(using: starting, sendWireAck: false) == nil,
                    "background delivery must not acknowledge a placeholder store")
        try require(try starting.container.mainContext.fetchCount(FetchDescriptor<WorkoutSession>()) == 0,
                    "background delivery must leave the temporary store empty")
        let reopened = WatchConnectivityManager(stagingFile: file)
        try require(reopened.pendingImportCount == 1, "deferred delivery survives relaunch exactly once")
        let receipt = reopened.drainPendingImports(using: controller, sendWireAck: false)
        try require(receipt?.importedCount == 1 && receipt?.workoutIDs == [queued.id], "ack follows commit")
        let retry = WatchConnectivityManager(stagingFile: file)
        try require(retry.pendingImportCount == 0, "committed queue drains on disk")
        retry.enqueueStagedWorkout(queued)
        try require(retry.drainPendingImports(using: controller, sendWireAck: false)?.duplicateCount == 1,
                    "retry after lost receipt acknowledges existing row")
        retry.enqueueStagedWorkout(WatchWorkoutPayload(title: "Empty", sets: []))
        try require(retry.drainPendingImports(using: controller, sendWireAck: false) == nil,
                    "an empty workout must not receive a commit receipt")
        let unreadable = Data("invalid".utf8)
        try unreadable.write(to: file)
        let blocked = WatchConnectivityManager(stagingFile: file)
        blocked.enqueueStagedWorkout(queued)
        try require(try Data(contentsOf: file) == unreadable, "unreadable staging file is preserved")

        // 6. Ack round-trip
        let ack = WatchSyncAck(workoutIDs: [workoutID], importedCount: 1, duplicateCount: 0)
        let ackWire = try WatchWireCodec.encode(ack, kind: .workoutAck)
        let decodedAck = WatchWireCodec.decode(WatchSyncAck.self, from: ackWire, expectedKind: .workoutAck)
        try require(decodedAck?.workoutIDs == [workoutID] && decodedAck?.importedCount == 1, "WatchSyncAck round-trips cleanly")
    }
}
#endif
