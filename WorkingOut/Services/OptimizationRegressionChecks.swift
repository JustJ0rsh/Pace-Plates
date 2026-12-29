#if DEBUG
import CoreLocation
import SwiftUI
import SwiftData

/// Exercised only by the explicit UI-test fixture, using independent local stores.
@MainActor
struct OptimizationRegressionChecksView: View {
    @State private var result = "Checking optimizations…"

    var body: some View {
        Text(result).accessibilityIdentifier("optimization.checks")
            .task {
                do {
                    try await runChecks()
                    result = "Optimization checks passed"
                } catch {
                    result = "Optimization checks failed: \(error.localizedDescription)"
                }
            }
    }

    private func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "OptimizationChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private func runChecks() async throws {
        let markdown = MarkdownView(text: "```5 × 5```\n# Next\n````swift\n```\n````\n```\npartial").processedLines
        try require(markdown.map(\.content) == ["```5 × 5```", "# Next", "```", "partial"],
                    "inline code, nested backticks and streamed code retain their content")
        try require(markdown.map(\.type) == [.regular, .heading(level: 1), .code, .code],
                    "only fenced blocks should render as code")
        try checkWorkoutTemplateImport()
        try checkSharedWorkoutOrder()
        try checkCardioPresentation()
        try await CardioWorkoutInboxService.checkReviewTransactions()
        try checkRunLeaderboardEligibility()
        try checkHealthSaveNotice()
        try checkBackgroundTracking()
        try RunPlanRegressionChecks.run()
        try WatchSyncRegressionChecks.run()
        try await RestoredRecordConsumerRegressionChecks.run()
        let source = PersistenceController(inMemory: true, cloudKitMode: .none)
        let context = source.container.mainContext
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let activities = [1: "cycling", 2: "stairStepper", 3: "stairClimbing"]
        for index in 0..<151 {
            let day = calendar.date(byAdding: .day, value: index == 3 ? -2 : -index, to: today)!
            context.insert(RunningSession(date: index == 3 ? day.addingTimeInterval(60) : day,
                distance: 1, distanceUnit: index == 3 ? "km" : "mi", duration: 3600,
                notes: index == 150 ? "oldest needle" : nil,
                activityType: activities[index] ?? "running"))
        }
        try context.save()
        let first = try RunHistoryStore.fetch(context: context, search: "", range: .all, activity: nil, limit: 30, now: now)
        let next = try RunHistoryStore.fetch(context: context, search: "", range: .all, activity: nil, limit: 60, now: now)
        try require(first.sessions.count == 30 && first.matchingCount == 151, "first database page")
        try require(next.sessions.count == 60 && Set(first.sessions.map(\.id)).isSubset(of: Set(next.sessions.map(\.id))), "expanded database page")
        let oldest = try RunHistoryStore.fetch(context: context, search: "needle", range: .all, activity: nil, limit: 30, now: now)
        try require(oldest.sessions.count == 1 && oldest.sessions[0].notes == "oldest needle", "search beyond loaded page")
        let cycle = try RunHistoryStore.fetch(context: context, search: "Cycle", range: .all, activity: nil, limit: 30, now: now)
        try require(cycle.matchingCount == 1 && cycle.totalCount == 151, "short page retains total history count")
        let recent = try RunHistoryStore.fetch(context: context, search: "", range: .days30, activity: nil, limit: 100, now: now)
        try require(recent.matchingCount == 30, "date filter")

        let week = HistoryChartRange.days7.domain(today: today)
        let weekly = try context.fetch(RunHistoryStore.chartDescriptor(domain: week, activity: nil))
        try require(weekly.count == 7 && weekly.last?.date == week.lowerBound, "chart includes first day at midnight")
        let previous = HistoryChartRange.days7.domain(today: calendar.date(byAdding: .day, value: -1, to: today)!)
        let prior = try context.fetch(RunHistoryStore.chartDescriptor(domain: previous, activity: nil))
        try require(prior.count == 7 && prior.first?.date == weekly[1].date, "chart excludes next midnight")
        let stairs = try context.fetch(RunHistoryStore.chartDescriptor(domain: week, activity: "stairClimbing"))
        let summary = RunHistoryStore.chartSummary(stairs, unit: "km")
        let mile = UnitConverter.distance(1, from: "mi", to: "km")
        try require(stairs.count == 2 && summary.daily.count == 1 && summary.daily.first?.value == mile + 1
            && summary.longest == mile, "both stair types contribute to the day but the longest activity is one session")

        let export = try await DataBackupService.exportAll(context: context)
        defer { try? FileManager.default.removeItem(at: export) }
        let target = PersistenceController(inMemory: true, cloudKitMode: .none)
        try await DataBackupService.import(from: export, context: target.container.mainContext)
        try await DataBackupService.import(from: export, context: target.container.mainContext)
        let restored = try target.container.mainContext.fetch(FetchDescriptor<RunningSession>())
        let sourceIDs = Set(try context.fetch(FetchDescriptor<RunningSession>()).map(\.id))
        try require(restored.count == 151 && Set(restored.map(\.id)) == sourceIDs, "backup round trip and repeat import")

        let coordinates = [
            RunCoordinate(latitude: 0, longitude: 0, timestamp: now),
            RunCoordinate(latitude: 0, longitude: 0.0001, timestamp: now.addingTimeInterval(1)),
            RunCoordinate(latitude: 0, longitude: 0.0002, timestamp: now.addingTimeInterval(101))
        ]
        let routeData = try JSONEncoder().encode(coordinates)
        for index in [3, 4, 5, 6, 32] { next.sessions[index].locations = routeData }
        try context.save()
        let candidates = RunHistoryStore.locationCandidates(first.sessions[...], cached: [first.sessions[3].persistentModelID: "Cached"])
        try require(candidates.map(\.id) == first.sessions[4...6].map(\.id), "indoor and cached runs do not consume lookup slots")
        let added = RunHistoryStore.locationCandidates(next.sessions.dropFirst(30), cached: [:])
        try require(added.map(\.id) == [next.sessions[32].id], "expanded page finds the new outdoor run")
        let route = RouteRenderPreparation.make(from: routeData)
        try require(route.segments.map(\.pace) == [.high, .low], "route speed uses irregular timestamps")
        let cycling = RouteSpeedScale(activity: "cycling")
        try require(cycling.labels == ("≤10", "10–15", ">15 mph"), "imperial ride legend")
        let metricRide = RouteSpeedScale(activity: "cycling", metric: true)
        try require(metricRide.labels == ("≤16", "16–24", ">24 km/h"), "metric ride legend")
        try require([4.0, 5.0, 7.0].map { cycling.classify(metersPerSecond: $0) } == [.low, .medium, .high],
                    "cycling colors use riding speeds")
        try require(metricRide.classify(metersPerSecond: 16 / 3.6) == .low &&
                    metricRide.classify(metersPerSecond: 24 / 3.6) == .medium, "metric ride boundaries")
        try require(RouteSpeedScale(activity: "rowing").labels.high == ">5 mph", "rowing legend")
        try require(RouteSpeedScale().labels == ("Walk", "Jog", "Run"), "running legend")
        let legacy = coordinates.map { RunCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
        let neutral = RouteRenderPreparation.make(from: try JSONEncoder().encode(legacy))
        // Adjacent edges of the same pace are drawn as a single polyline.
        try require(neutral.segments.map(\.pace) == [.unknown] &&
                    neutral.segments.first?.points.map(\.longitude) == legacy.map(\.longitude),
                    "legacy route keeps all three points without inventing pace")

        let recoveryURL = FileManager.default.temporaryDirectory.appendingPathComponent("RecoveryChecks-\(UUID())/run.json")
        defer { try? FileManager.default.removeItem(at: recoveryURL.deletingLastPathComponent()) }
        let recovery = RunRecoveryStore(url: recoveryURL)
        let snapshot = RunRecoverySnapshot(sessionID: UUID(), startDate: now, duration: 12,
            distanceMeters: 42, distanceUnit: "mi", activityType: "walking", plannedTarget: nil, points: [])
        recovery.save(snapshot)
        let loaded = await recovery.load()
        try require(loaded?.sessionID == snapshot.sessionID && loaded?.duration == 12, "ordered checkpoint write and read")
        recovery.clear()
        let cleared = await recovery.load()
        try require(cleared == nil, "discard removes checkpoint")

        source.reconcileExerciseLibraryIfNeeded(force: true)
        func libraryIDs() throws -> Set<PersistentIdentifier> {
            let reader = ModelContext(source.container)
            return Set(try reader.fetch(FetchDescriptor<ExerciseDefinition>()).map(\.persistentModelID))
        }
        let definitions = try libraryIDs()
        try require(!definitions.isEmpty, "maintenance populates the exercise library")
        source.reconcileExerciseLibraryIfNeeded()
        let after = try libraryIDs()
        try require(!context.hasChanges && after == definitions, "unchanged launch maintenance")
        try checkWeightWindowsAndBackupOrder(context: context)
        try checkPendingWorkoutCount(context: context)
        try checkCardioSuggestions(context: context)
    }

    private func checkCardioPresentation() throws {
        let ride = RunningSession(date: Date(), distance: 5, distanceUnit: "mi", duration: 1800, activityType: "cycling")
        try require(abs(CardioCalories.total(for: ride, weight: nil) - 220.5) < 0.001, "cycling estimate without weight")
        ride.distance = UnitConverter.distance(ride.distance, from: "mi", to: "km")
        ride.distanceUnit = "km"
        try require(abs(CardioCalories.total(for: ride, weight: nil) - 220.5) < 0.001, "metric cycling estimate at 10 mph")
        ride.distance = 5 * 1.60934
        try require(abs(CardioCalories.total(for: ride, weight: nil) - 220.5) < 0.001, "legacy conversion at 10 mph")
        ride.distance = 4.99
        ride.distanceUnit = "mi"
        try require(abs(CardioCalories.total(for: ride, weight: nil) - 147) < 0.001, "cycling estimate below 10 mph")
        ride.distance = 5
        let weight = WeightEntry(weight: 80, weightUnit: "kg")
        ride.calories = 0
        try require(CardioCalories.total(for: ride, weight: weight) == 252, "ignore empty health value and use latest kg")
        ride.calories = 315
        try require(CardioCalories.total(for: ride, weight: weight) == 315, "prefer recorded energy")
        for (type, title, symbol) in [("cycling", "Active Ride", "bicycle"), ("rowing", "Active Row", "figure.rower"),
                                     ("running", "Active Run", "figure.run"), ("walking", "Active Walk", "figure.walk"),
                                     ("hiking", "Active Hike", "figure.hiking")] {
            let attributes = RunningActivityAttributes(activityType: type)
            let decoded = try JSONDecoder().decode(RunningActivityAttributes.self, from: JSONEncoder().encode(attributes))
            try require(decoded.title == title && decoded.presentation.symbol == symbol, "activity display for \(type)")
        }
    }

    private func checkSharedWorkoutOrder() throws {
        let store = PersistenceController(inMemory: true, cloudKitMode: .none)
        let workout = WorkoutSession(title: "Repeat block")
        let names = ["Squat", "Bench Press", "Squat"]
        workout.exerciseLogs = [(2, 1), (0, 2), (1, 1), (0, 1)].map { order, number in
            ExerciseLog(reps: 8 - order, weight: 100, setNumber: number, exerciseName: names[order],
                        exerciseOrder: order, isCompleted: true)
        }
        // Coach numbers both values per set. A repeated copy keeps them without the Coach link.
        let coach = WorkoutSession(title: "Coach sets")
        coach.exerciseLogs = ["Bench Press", "Row", "Bench Press", "Row", "Bench Press"].enumerated().map { index, name in
            ExerciseLog(reps: 5, weight: 100, setNumber: index + 1, exerciseName: name, exerciseOrder: index, isCompleted: true)
        }
        for executionID in [UUID(), nil] {
            coach.coachExecutionID = executionID
            let groups = coach.exerciseGroups()
            try require(groups.map { $0.id.name } == ["Bench Press", "Row"] &&
                        groups.map { $0.logs.map(\.setNumber) } == [[1, 3, 5], [2, 4]], "coach sets stay with their exercise")
            try require(WorkoutSharingService.shared.convertToShared(coach).exercises.map(\.sets.count) == [3, 2],
                        "shared coach workout keeps sets together")
        }
        let shared = WorkoutSharingService.shared.convertToShared(workout)
        let decoded = try SharedWorkoutSession.decodeUntrusted(JSONEncoder().encode(shared))
        try require(decoded.exercises.map(\.name) == names && decoded.exercises.map(\.order) == [0, 1, 2] &&
                    decoded.exercises.map { $0.sets.map(\.setNumber) } == [[1, 2], [1], [1]], "shared exercise sequence")
        try WorkoutTemplateImport.save(decoded, in: store.container)
        let context = ModelContext(store.container)
        let templates = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        guard let imported = templates.first(where: { $0.importSourceSessionID == workout.id }) else {
            return try require(false, "missing round-trip template")
        }
        let service = WorkoutTemplateService.shared
        let restored = try service.createWorkoutFromTemplate(template: imported, context: context)
        try require(restored.displayedExerciseGroups.map { $0.id.name } == names &&
                    restored.displayedExerciseGroups.map { $0.logs.map(\.reps) } == [[8, 8], [7], [6]], "template start order and reps")
        let copy = try service.createTemplateFromWorkout(session: restored, context: context)
        try require(copy.exerciseCount == 3, "creating template retains repeated exercise")
        try service.updateTemplate(template: copy, from: restored, context: context)
        try require(copy.exercises?.sorted { $0.order < $1.order }.map(\.name) == names, "updating template keeps position")
    }

    private func checkRunLeaderboardEligibility() throws {
        try require(GameCenterService.countsTowardRunLeaderboards("running"), "runs reach the run leaderboards")
        for activity in ["cycling", "walking", "hiking", "rowing", "swimming", "elliptical", "stairStepper", "other", ""] {
            try require(!GameCenterService.countsTowardRunLeaderboards(activity), "\(activity) stays off the run leaderboards")
        }
    }

    private func checkBackgroundTracking() throws {
        for status in [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways] {
            try require(RunTracker.tracksInBackground(isActiveRun: true, isEnabled: true, status: status), "active runs continue in the background")
            try require(!RunTracker.tracksInBackground(isActiveRun: false, isEnabled: true, status: status), "location stops when no run is active")
            try require(!RunTracker.tracksInBackground(isActiveRun: true, isEnabled: false, status: status), "the background setting is respected")
        }
        for status in [CLAuthorizationStatus.notDetermined, .denied, .restricted] {
            try require(!RunTracker.tracksInBackground(isActiveRun: true, isEnabled: true, status: status), "no background tracking without permission")
        }
    }

    private func checkHealthSaveNotice() throws {
        let suite = "HealthSaveNoticeChecks"
        guard let defaults = UserDefaults(suiteName: suite) else { return try require(false, "notice test defaults") }
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let notice = HealthSaveNotice(defaults: defaults)
        notice.reportFailure("first")
        try require(notice.message == "first", "a failed Health save is shown")
        notice.dismiss()
        notice.reportFailure("second")
        try require(notice.message == nil, "a dismissed notice stays quiet for repeat failures")
        let relaunched = HealthSaveNotice(defaults: defaults)
        relaunched.reportFailure("third")
        try require(relaunched.message == nil, "the notice stays quiet after relaunch")
        relaunched.reportSuccess()
        relaunched.reportFailure("fourth")
        try require(relaunched.message == "fourth", "a new failure is shown once Health has worked again")
    }

    private func checkWorkoutTemplateImport() throws {
        enum Failure: Error { case simulated }
        let store = PersistenceController(inMemory: true, cloudKitMode: .none)
        let main = store.container.mainContext
        let rows = [("Press A", 0), ("Press A", 0), ("Press B", 1), ("Press B", 1), ("Press A", 2)]
        let session = SharedWorkoutSession(id: UUID(), title: "Duplicate pairs",
            exercises: rows.map { SharedExercise(id: UUID(), name: $0.0, order: $0.1, type: "strength", sets: []) },
            date: Date())
        let before = try main.fetchCount(FetchDescriptor<ExerciseDefinition>())
        let unrelated = WorkoutTemplate(title: "Unsaved work")
        main.insert(unrelated)
        do {
            try WorkoutTemplateImport.save(session, in: store.container) { writer in
                try require(writer !== main && !writer.autosaveEnabled && writer.hasChanges, "isolated import writer")
                throw Failure.simulated
            }
            try require(false, "import failure must propagate")
        } catch Failure.simulated {}
        try main.save()
        let reader = ModelContext(store.container)
        let templates = try reader.fetch(FetchDescriptor<WorkoutTemplate>())
        try require(templates.contains { $0.id == unrelated.id } && !templates.contains { $0.importSourceSessionID == session.id },
                    "failure preserves unrelated work without leaking partial imports")
        try require(try reader.fetchCount(FetchDescriptor<ExerciseDefinition>()) == before, "failed import leaks no definitions")
        try WorkoutTemplateImport.save(session, in: store.container)
        try WorkoutTemplateImport.save(session, in: store.container)
        let saved = try ModelContext(store.container).fetch(FetchDescriptor<WorkoutTemplate>()).filter { $0.importSourceSessionID == session.id }
        try require(saved.count == 1 && saved.first?.exerciseCount == 3 &&
            saved.first?.exercises?.map(\.order).sorted() == [0, 1, 2], "deduplicate pairs and preserve repeated exercises at distinct positions")
    }

    private func checkWeightWindowsAndBackupOrder(context: ModelContext) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let today = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
        let shared = UUID()
        let entries = [1, 0, 0, -29, -30, -100, -365, -400].map { distance in
            WeightEntry(id: shared, date: calendar.date(byAdding: .day, value: distance, to: today)!, weight: 80)
        }
        for entry in entries { context.insert(entry) }
        try context.save()
        for range in HistoryRange.allCases {
            let result = range.newestFirst(entries, by: \.date, relativeTo: today, calendar: calendar)
            let expected = entries.filter { range.contains($0.date, relativeTo: today, calendar: calendar) }
            try require(result.map(\.persistentModelID) == expected.map(\.persistentModelID),
                        "newest-first history preserves order and bounds across the daylight-saving transition")
        }
        let month = HistoryRange.days30.newestFirst(entries, by: \.date, relativeTo: today, calendar: calendar)
        try require(month.map(\.persistentModelID) == entries[1...3].map(\.persistentModelID),
                    "weight history includes the first day and excludes tomorrow")
        let ordered = BackupPhysicalGraph.sorted(entries)
        let keys = entries.map { String(describing: $0.persistentModelID) }
        try require(ordered.map { String(describing: $0.persistentModelID) } == keys.sorted(),
                    "backup keeps the physical order of rows sharing an app UUID")
    }

    private func checkPendingWorkoutCount(context: ModelContext) throws {
        let start = Date()
        let restoredID = UUID()
        func row(syncID: String, version: Int) -> HealthWorkoutInboxItem {
            let item = HealthWorkoutInboxItem(id: restoredID, healthWorkoutUUID: UUID().uuidString,
                startDate: start, endDate: start.addingTimeInterval(1800),
                activityType: "traditionalStrengthTraining", duration: 1800, sourceName: "Oura",
                sourceBundleIdentifier: "com.ouraring.oura", healthSyncIdentifier: syncID, healthSyncVersion: version)
            context.insert(item)
            return item
        }
        let earlier = row(syncID: "first", version: 1)
        let replacement = row(syncID: "first", version: 2)
        let distinct = row(syncID: "second", version: 1)
        try context.save()
        let count = WearableWorkoutInboxService.pendingBadgeCount(for: [earlier, replacement, distinct])
        try require(count == 2, "badge counts a replacement once and preserves a separate sync ID")
        replacement.startDate = start.addingTimeInterval(86_400)
        replacement.endDate = replacement.startDate.addingTimeInterval(1800)
        try context.save()
        try require(WearableWorkoutInboxService.pendingBadgeCount(for: [replacement, earlier]) == 1,
                    "a corrected time keeps its stable Health identity")
        try require(WearableWorkoutInboxService.pendingBadgeCount(for: [replacement, distinct]) == 2,
                    "independent workouts retain separate badges")
        let stored = try context.fetchCount(FetchDescriptor<HealthWorkoutInboxItem>())
        try require(stored == 3 && !context.hasChanges && earlier.healthSyncVersion == 1 &&
                    replacement.alternateHealthWorkoutUUIDsRaw.isEmpty, "badge preview leaves physical rows untouched")

        let linked = WorkoutSession(title: "Matched")
        let unrelated = WorkoutSession(id: linked.id, title: "Separate")
        context.insert(linked)
        context.insert(unrelated)
        unrelated.healthWorkoutUUID = UUID().uuidString
        let unrelatedHealthID = unrelated.healthWorkoutUUID
        linked.healthWorkoutUUID = earlier.healthWorkoutUUID
        earlier.status = .linked
        earlier.linkedWorkoutSessionID = linked.id
        try context.save()
        let matched = WearableWorkoutInboxService.createSession(from: earlier, context: context)
        try require(matched === linked && unrelated.healthDuration == nil,
                    "Health identity disambiguates restored sessions before attaching metrics")

        distinct.linkedWorkoutSessionID = linked.id
        try context.save()
        try require(WearableWorkoutInboxService.createSession(from: distinct, context: context) == nil &&
                    distinct.status == .pending, "ambiguous session UUID cannot select an unrelated workout")

        earlier.healthDeletionObservedAt = start.addingTimeInterval(-25 * 3600)
        try context.save()
        let expired = WearableWorkoutInboxService.reconcileForUITesting(
            importedWorkouts: [], deleted: [], observedAt: start, context: context
        )
        try require(expired && linked.healthWorkoutUUID == nil && unrelated.healthWorkoutUUID == unrelatedHealthID,
                    "expiring a wearable link leaves the sibling session intact")
    }

    private func checkCardioSuggestions(context: ModelContext) throws {
        func run(_ seconds: TimeInterval) -> RunningSession {
            let session = RunningSession(date: Date(timeIntervalSinceReferenceDate: seconds),
                                         distance: 5, distanceUnit: "km", duration: 1800)
            context.insert(session)
            return session
        }
        func pending(_ seconds: TimeInterval) -> CardioWorkoutInboxItem {
            let end = Date(timeIntervalSinceReferenceDate: seconds)
            let item = CardioWorkoutInboxItem(healthWorkoutUUID: UUID().uuidString,
                startDate: end.addingTimeInterval(-1800), endDate: end,
                activityType: "running", distanceMeters: 5000, duration: 1800,
                suggestedRunningSessionID: UUID())
            context.insert(item)
            return item
        }

        let later = run(300)
        let first = pending(-300)
        try context.save()
        CardioWorkoutInboxService.refreshSuggestedMatches(context: context)
        try require(first.suggestedRunningSessionID == later.id, "single cardio suggestion at confidence boundary")

        first.suggestedRunningSessionID = nil
        let earlier = run(86_400 - 300)
        let second = pending(86_400 + 300)
        run(86_400 + 300).metricSourceHealthWorkoutUUID = UUID().uuidString
        let ambiguous = pending(3 * 86_400)
        _ = run(3 * 86_400 - 30)
        _ = run(3 * 86_400 + 30)
        let unmatched = pending(6 * 86_400)
        let deleted = pending(0)
        deleted.healthDeletionObservedAt = Date()
        let retained = deleted.suggestedRunningSessionID
        let batch = (10..<22).map { day in
            let end = TimeInterval(day * 86_400)
            _ = run(end - 180)
            _ = run(end + 60)
            _ = run(end + 300)
            return pending(end)
        }
        try context.save()
        let allRuns = try context.fetch(FetchDescriptor<RunningSession>())
        CardioWorkoutInboxService.refreshSuggestedMatches(context: context)
        try require(batch.allSatisfy { item in
            let direct = CardioWorkoutInboxService.suggestedSession(for: item, in: allRuns)
            return direct != nil && item.suggestedRunningSessionID == direct?.id
        }, "indexed cardio choices match full-history ranking")
        try require(first.suggestedRunningSessionID == later.id && second.suggestedRunningSessionID == earlier.id,
                    "both adjacent windows and metric source exclusion")
        try require(ambiguous.suggestedRunningSessionID == nil && unmatched.suggestedRunningSessionID == nil,
                    "ambiguous and missing matches clear stale suggestions")
        try require(deleted.suggestedRunningSessionID == retained, "deleted activity suggestion left alone")

        run(30 * 86_400).id = later.id
        try context.save()
        CardioWorkoutInboxService.refreshSuggestedMatches(context: context)
        try require(first.suggestedRunningSessionID == nil && second.suggestedRunningSessionID == earlier.id,
                    "a duplicate session ID outside the search window invalidates only its own suggestion")
    }
}
#endif
