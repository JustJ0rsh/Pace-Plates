#if DEBUG
import Combine
import CoreData
import Foundation
import SwiftData

/// The same disposable-data checks run on the host and in isolated device QA.
enum WorkoutStatisticsRegressionChecks {
    enum Failure: Error { case failed(String) }

    @MainActor static func run() throws -> Int {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutStatistics-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema([ExerciseDefinition.self, WorkoutSession.self, ExerciseLog.self,
            RunningSession.self, RunningPlan.self, RunningPlanSession.self, TrainingPlan.self,
            PlannedSession.self, WeightEntry.self, AIConversation.self, WorkoutTemplate.self,
            TemplateExercise.self, HealthWorkoutInboxItem.self, CardioWorkoutInboxItem.self] + CoachPersistence.modelTypes)
        let configuration = ModelConfiguration("StatisticsFixture", schema: schema,
            url: directory.appendingPathComponent("fixture.store"), cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var count = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure.failed(message) }
            count += 1
        }
        for (value, unit) in [(300.0, "m"), (0.3, "km"), (300, " Meters ")] {
            let miles = UnitConverter.distance(value, from: unit, to: "mi")
            let km = UnitConverter.distance(value, from: unit, to: "km")
            try check(abs(miles - 0.18641136) < 0.000001 && abs(km - 0.3) < 0.000001,
                      "300 m and 0.3 km must show the same run distance")
            try check(Int(100 / miles) == 536 && Int(100 / km) == 333,
                      "100 seconds over 300 m must display 8:56/mi or 5:33/km")
            try check(UnitConverter.runDistance(value, unit: unit) == (0.3, "km"),
                      "meter records must not generate hundreds of whole-kilometer splits")
        }
        for unit in ["mi", "MI", "miles"] {
            try check(UnitConverter.runDistance(3.1, unit: unit) == (3.1, "mi"),
                      "mile aliases must retain the original number of miles")
        }
        try check(UnitConverter.runDistance(3.1, unit: " Kilometers ") == (3.1, "km"),
                  "kilometer aliases must retain the original number of kilometers")
        try check(UnitConverter.runDistance(3.1, unit: "unknown") == (3.1, "unknown"),
                  "do not relabel unknown distances")
        do {
            let memory = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            let library = try ModelContainer(for: schema, configurations: [memory])
            let catalog = ModelContext(library)
            let press = ExerciseDefinition(name: "QA Press", muscleGroup: "Chest")
            let ride = ExerciseDefinition(id: press.id, name: "QA Ride", muscleGroup: "Cardio")
            catalog.insert(press)
            let pending = ExerciseCatalogSelection(definition: press, equipment: .barbell)
            let unsaved = try catalog.fetch(FetchDescriptor<ExerciseDefinition>())
            try check(pending.resolve(in: unsaved) === press && pending.canLinkToCoach(in: unsaved),
                      "a single pending catalog insert can be selected before saving")
            catalog.insert(ride)
            try catalog.save()
            let picks = [press, ride].map { ExerciseCatalogSelection(definition: $0, equipment: .other) }
            let saved = try catalog.fetch(FetchDescriptor<ExerciseDefinition>())
            for rows in [saved, Array(saved.reversed())] {
                try check(picks.compactMap { $0.resolve(in: rows)?.persistentModelID } == [press.persistentModelID, ride.persistentModelID],
                          "restored UUID duplicates link each selected set to its own exercise in either fetch order")
                try check(!picks.contains { $0.canLinkToCoach(in: rows) },
                          "Coach cannot persist an ambiguous exercise UUID")
            }
            try check(picks[0].resolve(in: [ride]) == nil, "a missing exercise cannot silently link to another row")
        }
        count += try ExerciseLookupRegressionChecks.run()
        func session(_ title: String, status: CoachExecutionStatus = .inProgress) -> WorkoutSession {
            let value = WorkoutSession(date: Date(timeIntervalSince1970: 1_800_000_000), notes: "Retain", title: title,
                                       executionStatus: status)
            context.insert(value)
            return value
        }
        func log(_ session: WorkoutSession, reps: Int = 8, weight: Double = 25,
                 completed: Bool = false, type: String = "strength", duration: Int? = nil) -> ExerciseLog {
            let value = ExerciseLog(reps: reps, weight: weight, weightUnit: "kg", setNumber: 1,
                                    exerciseName: "Fixture", exerciseType: type, durationSeconds: duration,
                                    isCompleted: completed)
            value.workoutSession = session
            context.insert(value)
            return value
        }
        try check(WorkoutStatistics.normalizeExerciseName("  DB—Row  /  Farmer’s (2)  ") == "db row farmer s 2"
                  && WorkoutStatistics.normalizeExerciseName("  Développé—肩  ") == "développé 肩"
                  && WorkoutStatistics.normalizeExerciseName(" -- ! ") == "",
                  "exercise keys collapse punctuation and retain non-ASCII letters")
        try check(WorkoutStatistics.normalizeExerciseName("Squat 🏋️") == "squat  \u{FE0F}"
                  && WorkoutStatistics.normalizeExerciseName("Squat🏋️") == "squat \u{FE0F}"
                  && WorkoutStatistics.normalizeExerciseName("Row. \u{301}L") == "row  \u{301}l",
                  "preserve distinct imported names with variation selectors and combining marks")
        let row = ExerciseCatalogMetadata.PickerKeys(name: "Romanian Deadlifts", muscleGroup: "Lower-Back", equipment: .cable)
        for query in ["rdl", "deadlift", "lower back", "cable"] {
            try check(row.matches(normalizedQuery: query, canonicalQuery: ExerciseCatalogMetadata.canonicalKey(query)),
                      "cached picker matches name, aliases, displayed group and equipment")
        }
        let tagged = ExerciseCatalogMetadata.PickerKeys(name: "Wall Sits", muscleGroup: "Legs", equipment: .cable)
        try check(!tagged.matches(normalizedQuery: "bodyweight", canonicalQuery: "bodyweight")
                  && tagged.matches(normalizedQuery: "cable", canonicalQuery: "cable"),
                  "the displayed equipment override replaces default equipment in search")
        let duplicateRows = ["DB Rows", "Dumbbell Row - Set 3", "DB Press", "RDL", "Wall Sits", "Custom Holds"]
        let rowKeys = duplicateRows.map(ExerciseCatalogMetadata.NameKey.init)
        for raw in ["Dumbbell Rows", "one arm dumbbell row", "custom hold", "Romanian Deadlift", "---", "s"] {
            let candidate = ExerciseCatalogMetadata.NameKey(raw)
            let matches = zip(duplicateRows, rowKeys).compactMap { $1.isNearDuplicate(of: candidate) ? $0 : nil }
            try check(matches == ExerciseCatalogMetadata.nearDuplicates(of: raw, among: duplicateRows),
                      "cached duplicates preserve suffix, shorthand, aliases and ordering")
        }

        let reclassified = log(session("Strength with edited category"), reps: 8, weight: 135)
        let definition = ExerciseDefinition(name: "Bench Press", muscleGroup: "Chest", isUserDefined: true)
        context.insert(definition)
        reclassified.exerciseDefinition = definition
        definition.muscleGroup = "Cardio"
        try check(!WorkoutSetInput.isCardio(reclassified), "a category edit cannot turn a historical strength set into cardio")
        try check(WorkoutSetInput.decimal("22,5") == 22.5 && WorkoutSetInput.decimal("22.5") == 22.5,
                  "both decimal separators work")
        for value in ["22,3.4", "-5", "nan", "inf"] {
            try check(WorkoutSetInput.decimal(value) == nil, "invalid measurements must not be saved")
        }
        for weight in [41.25, 0.125, 22.6796185] {
            try check(WorkoutSetInput.decimal(WorkoutSetInput.editableDecimal(weight)) == weight,
                      "opening an editor preserves the stored weight")
        }
        try check(WorkoutSetInput.isEmptyCardio(duration: 0, distance: "", calories: "", heartRate: "", notes: " "),
                  "unused cardio drafts are discarded")
        try check(WorkoutSetInput.isEmptyCardio(duration: 0, distance: "0,00", calories: " 0 ", heartRate: "0", notes: ""),
                  "zero-only drafts do not leave empty sets behind")
        try check(WorkoutSetInput.wholeNumber("  8 ") == 8 && WorkoutSetInput.wholeNumber(" 250\n") == 250
                  && WorkoutSetInput.wholeNumber("-1") == nil && WorkoutSetInput.wholeNumber("2.5") == nil,
                  "whole numbers tolerate pasted whitespace but reject negatives and fractions")
        try check(WorkoutSetInput.decimal(WorkoutSetInput.weightLabel(41.25)) == 41.25
                  && WorkoutSetInput.weightLabel(135) == "135", "weight hints preserve fractional plates")
        for index in 0..<4 {
            var fields = Array(repeating: "", count: 4)
            fields[index] = "1"
            try check(!WorkoutSetInput.isEmptyCardio(duration: 0, distance: fields[0], calories: fields[1],
                                                      heartRate: fields[2], notes: fields[3]),
                      "partial cardio entries are retained without a duration")
        }
        let squat = log(session("Squat leaderboard"), weight: 180, completed: true)
        squat.exerciseName = "Bodyweight Squats"
        try check(!ExerciseCatalogMetadata.qualifiesForStrengthScore(squat, equipmentOverride: nil),
                  "body weight is never submitted as a squat record")
        squat.loadBasis = "addedToBodyweight"
        try check(ExerciseCatalogMetadata.qualifiesForStrengthScore(squat, equipmentOverride: nil),
                  "explicit added load remains eligible")
        squat.exerciseName = "Back Squat"
        squat.loadBasis = nil
        try check(ExerciseCatalogMetadata.qualifiesForStrengthScore(squat, equipmentOverride: nil)
                  && !ExerciseCatalogMetadata.qualifiesForStrengthScore(squat, equipmentOverride: .bodyweight),
                  "honor device bodyweight tags while retaining normal loaded squats")

        let loaded = log(session("Tagged exercise"), weight: 20, completed: true)
        loaded.exerciseName = "Custom rotation"
        let rotation = ExerciseDefinition(name: "Custom rotation", muscleGroup: "Core", isUserDefined: true)
        context.insert(rotation)
        loaded.exerciseDefinition = rotation
        try check(!ExerciseCatalogMetadata.qualifiesForStrengthScore(loaded, equipmentOverride: nil)
                  && ExerciseCatalogMetadata.qualifiesForStrengthScore(loaded, equipmentOverride: .dumbbell),
                  "an explicit equipment tag overrides inferred bodyweight for custom core exercises")
        loaded.exerciseName = "Dips"
        try check(ExerciseCatalogMetadata.qualifiesForStrengthScore(loaded, equipmentOverride: .machine),
                  "a machine tag overrides the default equipment")
        loaded.loadBasis = "assistance"
        try check(!ExerciseCatalogMetadata.qualifiesForStrengthScore(loaded, equipmentOverride: .machine),
                  "machine assistance is never external load")

        let source = session("Per-side template")
        let curl = log(source, reps: 8, weight: 25.5)
        curl.exerciseName = "Dumbbell Curls"
        curl.isIsolated = true
        curl.notes = "Keep form"
        let ordinary = log(source, reps: 6, weight: 20)
        ordinary.exerciseName = curl.exerciseName
        ordinary.setNumber = 2
        ordinary.notes = "Slow descent"
        let crunch = log(source, reps: 10, weight: 0)
        crunch.exerciseName = "Bicycle Crunches"
        let templates = WorkoutTemplateService.shared
        let template = try templates.createTemplateFromWorkout(session: source, context: context)
        guard let curlExercise = template.exercises?.first(where: { $0.name == curl.exerciseName }),
              let curlNotes = curlExercise.notes else { throw Failure.failed("missing mixed curl sets") }
        // Version 2.5.4 reads only the ordinary strength lines, even in a mixed template.
        let strengthLines = curlNotes.components(separatedBy: "\n").filter { $0.hasPrefix("Set ") }
        try check(strengthLines == ["Set 1: 16 reps @ 25.5 kg | Keep form", "Set 2: 6 reps @ 20 kg | Slow descent"],
                  "older readers retain both sets with total reps, loads and notes")
        try check(curlExercise.sets == 2 && curlExercise.reps == 16
                  && curlExercise.suggestedWeight == 25.5 && curlExercise.weightUnit == "kg",
                  "template fallback preserves the first set's total reps and load")
        let replay = try templates.createWorkoutFromTemplate(template: template, context: context)
        let copies = replay.exerciseLogs ?? []
        let replayedCurls = copies.filter { $0.exerciseName == curl.exerciseName }.sorted { $0.setNumber < $1.setNumber }
        try check(copies.count == 3 && replayedCurls.count == 2
                  && replayedCurls[0].isIsolated && replayedCurls[0].reps == 8
                  && replayedCurls[0].weight == 25.5 && replayedCurls[0].notes == "Keep form"
                  && !replayedCurls[1].isIsolated && replayedCurls[1].reps == 6
                  && replayedCurls[1].weight == 20 && replayedCurls[1].notes == "Slow descent",
                  "template replay keeps per-side reps, loads and notes attached to the correct set")
        try check(copies.contains { $0.exerciseName == "Bicycle Crunches" && !WorkoutSetInput.isCardio($0) },
                  "unlinked template crunches remain strength sets")
        copies.forEach { $0.isCompleted = true }
        try check(WorkoutStatistics.strengthSummaryByExercise(from: WorkoutStatistics.confirmedStrengthSets(in: source), targetUnit: "kg")
                  == WorkoutStatistics.strengthSummaryByExercise(from: WorkoutStatistics.confirmedStrengthSets(in: replay), targetUnit: "kg"),
                  "template reuse preserves the per-limb strength estimate")

        curlExercise.notes = curlNotes.replacingOccurrences(of: "16 reps", with: "14 reps")
        let editedCurls = try templates.createWorkoutFromTemplate(template: template, context: context).exerciseLogs ?? []
        try check(editedCurls.contains { $0.exerciseName == curl.exerciseName && $0.reps == 14 && !$0.isIsolated },
                  "an edited rep count takes precedence over stale per-side metadata")
        curlExercise.notes = "Set 1: 7 x 2 @ 15.5 kg\n  Note: Alternate\nSet 2: 5 reps @ 10 kg"
        let sharedCurls = try templates.createWorkoutFromTemplate(template: template, context: context).exerciseLogs ?? []
        try check(sharedCurls.count == 3 && sharedCurls.contains {
            $0.isIsolated && $0.reps == 7 && $0.weight == 15.5 && $0.notes == "Alternate"
        } && sharedCurls.contains { !$0.isIsolated && $0.reps == 5 && $0.weight == 10 },
                  "existing shared x 2 sets still replay alongside ordinary sets")

        do {
            let workout = session("Custom exercise history")
            let custom = ExerciseDefinition(name: "Back Flip", muscleGroup: "Core", isUserDefined: true)
            context.insert(custom)
            let recorded = log(workout), fallback = log(workout), unnamed = log(workout)
            recorded.exerciseName = " Back Flip "
            recorded.exerciseDefinition = custom
            fallback.exerciseName = " "
            fallback.exerciseDefinition = custom
            unnamed.exerciseName = nil
            try check(WorkoutStatistics.historyCounts(in: workout) == (1, 3),
                      "history counts all sets and merges matching recorded and custom names")
            custom.name = "Back Flip Hold"
            try check(WorkoutStatistics.historyCounts(in: workout) == (2, 3),
                      "only a missing recorded name follows a renamed definition")
            unnamed.exerciseName = "Back Flip Hold"
            recorded.exerciseName = "Back Flip Hold"
            try check(WorkoutStatistics.historyCounts(in: workout) == (1, 3),
                      "same-size edits refresh names without adding sets")
        }

        let manual = session("Yesterday's manually entered workout")
        let first = log(manual), second = log(manual, reps: 5, weight: 10)
        try context.save()
        let originalID = manual.id, originalDate = manual.date, originalStatus = manual.executionStatusRaw
        let originalNotes = manual.notes, originalProvenance = manual.completionProvenance
        try check(!WorkoutStatistics.isPlanned(manual), "unmarked manual history remains manual")
        try check(WorkoutStatistics.hasActivity(manual), "unchecked manually entered values are activity")
        try check(WorkoutStatistics.confirmedLogs(in: manual).count == 2,
                  "manual values do not require set circles or receipt backfill")
        try check(WorkoutStatistics.volume(for: manual, unit: "kg") == 250,
                  "manual volume includes every valid entered set")
        try check(!first.isCompleted && !second.isCompleted && first.actualReps == nil && first.actualWeight == nil,
                  "reading statistics does not backfill completion flags or actuals")
        try check(manual.id == originalID && manual.date == originalDate && manual.notes == originalNotes
                    && manual.executionStatusRaw == originalStatus && manual.completionProvenance == originalProvenance
                    && manual.endedAt == nil, "statistics preserve all workout state")
        first.actualReps = 1; first.actualWeight = 1
        try check(WorkoutStatistics.volume(for: manual, unit: "kg") == 250,
                  "stale optional actual fields do not hide newer manual editor values")
        first.reps = 10; first.weight = 30
        try check(WorkoutStatistics.volume(for: manual, unit: "kg") == 350,
                  "manual edits immediately update volume without a completion toggle")
        try context.save()
        let reopenedContainer = try ModelContainer(for: schema, configurations: [configuration])
        let reopened = ModelContext(reopenedContainer)
        let storedFirst = try reopened.fetch(FetchDescriptor<ExerciseLog>()).first { $0.id == first.id }!
        let storedSession = try reopened.fetch(FetchDescriptor<WorkoutSession>()).first { $0.id == manual.id }!
        try check(WorkoutStatistics.volume(for: storedSession, unit: "kg") == 350 && !storedFirst.isCompleted,
                  "persisted unchecked manual history is included after reopening")
        try check(storedFirst.actualReps == 1 && storedFirst.actualWeight == 1
                    && storedSession.executionStatusRaw == originalStatus,
                  "projections leave optional actual fields and status untouched")
        let inverseMissing = WorkoutSession(title: "Legacy parent membership")
        let parentOwnedLog = ExerciseLog(reps: 8, weight: 25, weightUnit: "kg")
        inverseMissing.exerciseLogs = [parentOwnedLog]
        try check(WorkoutStatistics.acceptsParentMembership(ownerID: nil, sessionID: inverseMissing.id),
                  "missing inverse accepts explicit parent membership")
        try check(WorkoutStatistics.acceptsParentMembership(ownerID: inverseMissing.id, sessionID: inverseMissing.id),
                  "matching inverse accepts parent membership")
        try check(!WorkoutStatistics.acceptsParentMembership(ownerID: UUID(), sessionID: inverseMissing.id),
                  "conflicting explicit inverse rejects parent membership")
        try check(WorkoutStatistics.volume(for: inverseMissing, unit: "kg") == 200
                    && WorkoutStatistics.confirmedLogs(in: inverseMissing).map(\.id) == [parentOwnedLog.id],
                  "real parent membership preserves valid set volume")
        try check(parentOwnedLog.workoutSession?.id == inverseMissing.id,
                  "projection preserves the SwiftData reconstructed inverse")

        let empty = session("Empty")
        _ = log(empty, reps: 0, weight: 100)
        try check(!WorkoutStatistics.hasActivity(empty) && WorkoutStatistics.confirmedLogs(in: empty).isEmpty,
                  "zero default reps and suggested weight do not invent activity")
        let legacy = session("Historical", status: .legacyRecorded)
        _ = log(legacy)
        try check(WorkoutStatistics.hasActivity(legacy) && WorkoutStatistics.volume(for: legacy, unit: "kg") == 200,
                  "legacy manual history keeps its numeric meaning")
        let emptyLegacy = session("Legacy empty", status: .legacyRecorded)
        try check(WorkoutStatistics.hasActivity(emptyLegacy), "legacy manual activity status remains compatible")

        let planned = session("Explicit plan")
        planned.completionProvenance = "planned_workout"
        let target = log(planned, reps: 100, weight: 100)
        let performed = log(planned, completed: true)
        try check(WorkoutStatistics.isPlanned(planned), "explicit plan marker enables checked-set semantics")
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 200,
                  "only checked planned sets contribute volume")
        try check(WorkoutStatistics.confirmedLogs(in: planned).map(\.id) == [performed.id],
                  "unchecked planned targets are excluded independently")
        performed.isCompleted = false
        try check(!WorkoutStatistics.hasActivity(planned), "a wholly unchecked plan is not performed activity")
        do {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let day = calendar.startOfDay(for: legacy.date)
            let previous = day.addingTimeInterval(-86_400)
            let next = day.addingTimeInterval(86_400)
            planned.date = next
            emptyLegacy.date = previous
            let older = session("Outside chart window", status: .legacyRecorded)
            older.date = previous.addingTimeInterval(-1)
            _ = log(older)
            func chart(_ category: String? = nil) -> [Date: Double] {
                WorkoutStatistics.dailyVolume(newestFirst: [planned, legacy, manual, emptyLegacy, older],
                    since: previous, through: next, unit: "kg", category: category, calendar: calendar)
            }
            try check(chart() == [day: 550, previous: 0], "daily volume honors window, zero days and unchecked plans")
            try check(chart("Legs") == [day: 0, previous: 0], "filtered days with activity remain on the chart")
            performed.isCompleted = true
            try check(chart()[next] == 200, "checking a set immediately adds its day")
            try check(WorkoutStatistics.dailyVolume(newestFirst: [planned, legacy], since: previous,
                       through: next.addingTimeInterval(-1), unit: "kg", calendar: calendar)[next] == nil,
                       "future logged activity is excluded from historical volume")
            performed.isCompleted = false
            planned.date = legacy.date
            emptyLegacy.date = legacy.date
        }
        target.actualReps = 100; target.actualWeight = 100
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 0,
                  "unchecked copied actual fields cannot promote a planned target")
        performed.isCompleted = true; performed.actualReps = 6; performed.actualWeight = 20
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 120,
                  "checked planned logs prefer their recorded actual values")
        performed.actualReps = 0; performed.actualWeight = 0
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 0 && !WorkoutStatistics.hasActivity(planned),
                  "explicit zero actuals never fall back to nonzero planned targets")
        performed.actualReps = 6; performed.actualWeight = .infinity
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 0 && !WorkoutStatistics.hasActivity(planned),
                  "invalid actuals never become prescribed planned values")
        performed.actualWeight = nil
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 0 && !WorkoutStatistics.hasActivity(planned),
                  "incomplete actuals never invent a performed load")
        performed.actualDurationSeconds = 45
        try check(WorkoutStatistics.hasActivity(planned)
                    && WorkoutStatistics.confirmedLogs(in: planned).map(\.id) == [performed.id],
                  "completed Coach reps plus time remain activity when optional load is blank")
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 0
                    && WorkoutStatistics.volume(for: planned, unit: "lbs") == 0,
                  "timed Coach reps without load never invent lifting volume")
        try check(performed.actualWeight == nil && performed.actualReps == 6 && performed.actualDurationSeconds == 45,
                  "timed projection never fills or changes optional actual measurements")
        performed.isCompleted = false
        try check(!WorkoutStatistics.hasActivity(planned), "unchecked timed prescriptions remain excluded")
        performed.isCompleted = true
        for duration in [0.0, -1, Double.nan, Double.infinity] {
            performed.actualDurationSeconds = duration
            try check(!WorkoutStatistics.hasActivity(planned), "blank load plus invalid duration is not activity")
        }
        performed.actualDurationSeconds = 45
        for weight in [-1.0, Double.nan, Double.infinity] {
            performed.actualWeight = weight
            try check(!WorkoutStatistics.hasActivity(planned), "invalid entered loads remain rejected even with time")
        }
        performed.actualWeight = 20
        try check(WorkoutStatistics.volume(for: planned, unit: "kg") == 120,
                  "complete reps and load retain strength volume when duration is present")
        performed.actualWeight = nil; performed.actualDurationSeconds = nil

        try checkHomeHistory(directory: directory, schema: schema, check: check)

        // A separate store prevents other fixture activity from masking streak failures.
        let streakConfig = ModelConfiguration("TimedStreakFixture", schema: schema,
            url: directory.appendingPathComponent("timed-streak.store"), cloudKitDatabase: .none)
        let streakContainer = try ModelContainer(for: schema, configurations: [streakConfig])
        let streakContext = ModelContext(streakContainer)
        streakContext.autosaveEnabled = false
        let timedWorkout = WorkoutSession(date: Date(), title: "Timed Coach fixture", executionStatus: .completed)
        timedWorkout.coachExecutionID = UUID()
        let timedSet = ExerciseLog(reps: 6, weight: 0, weightUnit: "kg", isCompleted: true)
        timedSet.actualReps = 6; timedSet.actualDurationSeconds = 45
        timedSet.workoutSession = timedWorkout
        streakContext.insert(timedWorkout); streakContext.insert(timedSet)
        try streakContext.save()
        try check(StreakService.streaks(using: streakContext) == (1, 1),
                  "a timed Coach workout without load contributes to both streaks")
        let reopenedStreak = try ModelContainer(for: schema, configurations: [streakConfig])
        let persistedContext = ModelContext(reopenedStreak)
        try check(StreakService.streaks(using: persistedContext) == (1, 1),
                  "timed Coach streak evidence survives reopening the store")
        timedSet.isCompleted = false; try streakContext.save()
        try check(StreakService.streaks(using: streakContext) == (0, 0),
                  "unchecking the only timed set removes its streak evidence")
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        timedWorkout.date = reference
        timedSet.isCompleted = true
        for offset in [0, -1, -7, -21] {
            let date = Calendar.current.date(byAdding: .day, value: offset, to: reference)!
            streakContext.insert(RunningSession(date: date, distance: 1, duration: 300))
        }
        try streakContext.save()
        try check(StreakService.streaks(using: streakContext) == (2, 2),
                  "runs and lifts share days and weeks and stop at the first gap")
        let repeated = session("Repeat workout targets")
        repeated.completionProvenance = "planned_workout"
        _ = log(repeated, reps: first.reps, weight: first.weight)
        try check(!WorkoutStatistics.hasActivity(repeated), "repeated targets marked as planned wait for checked sets")
        for keyPath in [\WorkoutSession.sourceTemplateID, \WorkoutSession.coachExecutionID, \WorkoutSession.plannedSessionID] {
            let scheduled = session("Existing planned source")
            scheduled[keyPath: keyPath] = UUID()
            let scheduledLog = log(scheduled)
            try check(WorkoutStatistics.isPlanned(scheduled) && !WorkoutStatistics.hasActivity(scheduled),
                      "existing template, Coach and scheduled IDs all enforce planned semantics")
            scheduledLog.isCompleted = true
            try check(WorkoutStatistics.hasActivity(scheduled) && WorkoutStatistics.volume(for: scheduled, unit: "kg") == 200,
                      "checked existing planned sources retain activity")
        }
        let plannedLegacy = session("Legacy template", status: .legacyRecorded)
        plannedLegacy.sourceTemplateID = UUID(); _ = log(plannedLegacy)
        try check(!WorkoutStatistics.hasActivity(plannedLegacy), "an unchecked legacy plan does not bypass planned semantics")

        let bodyweight = session("Bodyweight")
        _ = log(bodyweight, reps: 12, weight: 0)
        try check(WorkoutStatistics.hasActivity(bodyweight) && WorkoutStatistics.volume(for: bodyweight, unit: "kg") == 0,
                  "positive bodyweight reps count as activity with honest zero external volume")
        let cardio = session("Manual cardio")
        _ = log(cardio, reps: 1, weight: 0, type: "cardio", duration: 600)
        try check(WorkoutStatistics.hasActivity(cardio) && WorkoutStatistics.volume(for: cardio, unit: "kg") == 0,
                  "positive manual cardio duration adds activity but no lifting volume")
        let emptyCardio = session("Untouched cardio")
        _ = log(emptyCardio, type: "cardio", duration: 0)
        try check(!WorkoutStatistics.hasActivity(emptyCardio), "cardio defaults do not count strength placeholder fields")
        let distanceOnly = session("Manual distance")
        let run = log(distanceOnly, reps: 1, weight: 0, type: "cardio")
        run.distance = 2.5
        try check(!WorkoutStatistics.hasActivity(distanceOnly), "a distance without units is ambiguous")
        run.distanceUnit = "km"
        try check(WorkoutStatistics.hasActivity(distanceOnly) && WorkoutStatistics.volume(for: distanceOnly, unit: "kg") == 0,
                  "distance alone counts as activity without adding lifting volume")
        try check(WorkoutStatistics.confirmedHistorySets(in: distanceOnly, normalizedExerciseName: "fixture")
            .first?.summaryText == "\(2.5.formatted()) km", "history shows a distance-only cardio entry")
        let distanceTemplate = try templates.createTemplateFromWorkout(session: distanceOnly, context: context)
        let replayedRun = try templates.createWorkoutFromTemplate(template: distanceTemplate, context: context).exerciseLogs?.first
        try check(replayedRun?.isCardio == true && replayedRun?.durationSeconds == nil
                  && replayedRun?.distance == 2.5 && replayedRun?.distanceUnit == "km",
                  "distance-only local templates must not invent a zero duration")
        // Older backups defaulted a missing exercise type to strength.
        for type: String? in [nil, "strength", "Cardio"] {
            let legacyCardio = session("Legacy cardio")
            let legacyRun = log(legacyCardio, reps: 1, weight: 0, duration: 1500)
            legacyRun.exerciseType = type
            legacyRun.distance = 5
            legacyRun.distanceUnit = "km"
            legacyRun.caloriesBurned = 260
            legacyRun.avgHeartRate = 142
            let legacyTemplate = try templates.createTemplateFromWorkout(session: legacyCardio, context: context)
            let replayedLegacy = try templates.createWorkoutFromTemplate(template: legacyTemplate, context: context).exerciseLogs?.first
            try check(replayedLegacy?.isCardio == true && replayedLegacy?.durationSeconds == 1500
                      && replayedLegacy?.distance == 5 && replayedLegacy?.distanceUnit == "km"
                      && replayedLegacy?.caloriesBurned == 260 && replayedLegacy?.avgHeartRate == 142,
                      "legacy cardio with a placeholder rep keeps its measurements on template replay")
        }
        distanceTemplate.exercises?.first?.notes = "Set 1: 3.10 mi\nSet 2: 12:05 2.0 km ; calories=110 ; avgHR=130"
        let sharedRuns = (try templates.createWorkoutFromTemplate(template: distanceTemplate, context: context).exerciseLogs ?? [])
            .sorted { $0.setNumber < $1.setNumber }
        try check(sharedRuns.count == 2 && sharedRuns[0].isCardio && sharedRuns[0].durationSeconds == nil
                  && sharedRuns[0].distance == 3.1 && sharedRuns[0].distanceUnit == "mi"
                  && sharedRuns[1].durationSeconds == 725 && sharedRuns[1].distance == 2
                  && sharedRuns[1].caloriesBurned == 110 && sharedRuns[1].avgHeartRate == 130,
                  "shared templates keep both distance-only and timed sets")
        let strengthExercise = distanceTemplate.exercises?.first
        strengthExercise?.name = "Back Squat"
        strengthExercise?.sets = 2
        strengthExercise?.reps = 8
        strengthExercise?.suggestedWeight = 70
        for note in ["Set 1: 8 reps", "Set 1: 8"] {
            strengthExercise?.notes = note
            let logs = try templates.createWorkoutFromTemplate(template: distanceTemplate, context: context).exerciseLogs ?? []
            try check(logs.count == 2 && logs.allSatisfy {
                !$0.isCardio && $0.reps == 8 && $0.weight == 70 && $0.distance == nil
            }, "freeform strength notes must not turn into distance-only cardio")
        }
        strengthExercise?.notes = nil
        for (name, reps, load, type) in [("Burpees", 1, 0.0, "strength"),
                                         ("Burpees", 0, 10.0, "strength"),
                                         ("Running", 0, 0.0, "cardio")] {
            strengthExercise?.name = name
            strengthExercise?.reps = reps
            strengthExercise?.suggestedWeight = load
            let logs = try templates.createWorkoutFromTemplate(template: distanceTemplate, context: context).exerciseLogs ?? []
            try check(logs.count == 2 && logs.allSatisfy {
                $0.exerciseType == type && $0.reps == reps && $0.weight == load
            }, "plain \(name) template with \(reps) reps and \(load) load should replay as \(type)")
        }
        let timed = session("Timed strength")
        _ = log(timed, reps: 0, weight: 0, duration: 60)
        try check(WorkoutStatistics.hasActivity(timed) && WorkoutStatistics.volume(for: timed, unit: "kg") == 0,
                  "timed strength remains activity without invented reps")
        for badWeight in [-1.0, Double.nan, Double.infinity] {
            let invalid = session("Invalid weight")
            _ = log(invalid, weight: badWeight)
            try check(!WorkoutStatistics.hasActivity(invalid) && WorkoutStatistics.volume(for: invalid, unit: "kg") == 0,
                      "invalid weight never creates activity or nonfinite volume")
        }
        let negative = session("Negative reps")
        _ = log(negative, reps: -2)
        try check(!WorkoutStatistics.hasActivity(negative), "negative reps are not activity")
        let invalidUnit = session("Unknown unit")
        let invalidUnitLog = log(invalidUnit); invalidUnitLog.weightUnit = "unknown"
        try check(!WorkoutStatistics.hasActivity(invalidUnit), "unknown weight units are not silently relabeled")
        let huge = session("Bounded arithmetic")
        let hugeLog = log(huge, reps: Int.max, weight: 1); hugeLog.isIsolated = true
        try check(WorkoutStatistics.volume(for: huge, unit: "kg").isFinite,
                  "unilateral Int.max reps cannot overflow integer arithmetic")
        hugeLog.weight = Double.greatestFiniteMagnitude
        try check(WorkoutStatistics.volume(for: huge, unit: "kg") == 0
                    && WorkoutStatistics.volume(for: huge, unit: "lbs") == 0,
                  "overflowing multiplication or conversion never produces infinite volume")
        let accumulation = session("Overflowing total")
        _ = log(accumulation, reps: 1, weight: Double.greatestFiniteMagnitude)
        _ = log(accumulation, reps: 1, weight: Double.greatestFiniteMagnitude)
        try check(WorkoutStatistics.volume(for: accumulation, unit: "kg").isFinite,
                  "multiple finite contributions cannot overflow the session total")
        try check(WorkoutStatistics.sumFiniteVolumes([Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude]).isFinite,
                  "day aggregation cannot overflow from individually finite session volumes")
        try check(WorkoutStatistics.sumFiniteVolumes([10, -1, .nan, .infinity, -.infinity, 20]) == 30,
                  "day aggregation rejects negative and nonfinite inputs without losing valid volumes")
        try check(WorkoutStatistics.sumFiniteVolumes([]) == 0,
                  "empty day aggregation produces zero")
        try check(WorkoutStatistics.volume(for: manual, unit: "unknown") == 0,
                  "unknown target units do not mislabel volume")
        let category = ExerciseDefinition(name: "Fixture", muscleGroup: "Chest")
        context.insert(category); first.exerciseDefinition = category
        try check(WorkoutStatistics.volume(for: manual, unit: "kg", category: "Chest") == 300
                    && WorkoutStatistics.volume(for: manual, unit: "kg", category: "Back") == 0,
                  "category filtering respects eligible set values")
        try check(WorkoutStatistics.volume(for: manual, unit: "kg", logIDs: [first.id]) == 300
                    && WorkoutStatistics.volume(for: manual, unit: "kg", logIDs: [second.id]) == 50,
                  "per-exercise subsets use the same validated set measurements")
        try check(WorkoutStatistics.volume(for: manual, unit: "kg", logIDs: []) == 0
                    && WorkoutStatistics.volume(for: manual, unit: "kg", logIDs: [UUID()]) == 0,
                  "empty or unknown subsets never fall back to total volume")
        try check(WorkoutStatistics.volume(for: planned, unit: "kg", logIDs: [target.id]) == 0,
                  "subset volume cannot bypass unchecked planned-set exclusion")
        try check(abs(WorkoutStatistics.volume(for: manual, unit: "lbs") - UnitConverter.weight(350, from: "kg", to: "lbs")) < 0.0001,
                  "volume conversion uses the production converter")
        let quick = session("Mixed Quick View")
        quick.sourceTemplateID = UUID()
        let quickLift = log(quick, reps: 3, weight: 12, completed: true)
        quickLift.exerciseName = "  Curl  "
        quickLift.isIsolated = true
        let unchecked = log(quick, reps: 5, weight: 100)
        unchecked.exerciseName = "Curl"
        let quickRun = log(quick, completed: true, type: "cardio", duration: 90)
        quickRun.exerciseName = "Run"
        let detail = WorkoutStatistics.breakdown(for: quick, unit: "kg")
        try check(detail.setCount == 3 && detail.totalVolume == 72 && detail.exercises.map(\.name) == ["Curl", "Run"]
                  && detail.exercises.map(\.sets) == [2, 1] && detail.exercises.map(\.volume) == [72, 0],
                  "Quick View counts all sets, grouping by trimmed name, and measures only confirmed lifts")

        let canceled = session("Canceled", status: .canceled)
        _ = log(canceled, completed: true); canceled.healthDuration = 600
        try check(!WorkoutStatistics.hasActivity(canceled) && WorkoutStatistics.volume(for: canceled, unit: "kg") == 0,
                  "canceled workouts cannot regain activity from checked or Health fields")
        let health = session("Health duration", status: .completed)
        health.healthDuration = 600
        try check(WorkoutStatistics.hasActivity(health), "finite positive Health duration remains activity evidence")
        health.healthDuration = .infinity
        try check(!WorkoutStatistics.hasActivity(health), "nonfinite Health duration is excluded")
        health.executionStatusRaw = "unknown"; health.healthDuration = 600
        try check(!WorkoutStatistics.hasActivity(health), "unknown status is not silently promoted")

        // MARK: - Est. 1RM projection checks
        let e1rmManual = session("Manual 1RM")
        let benchDef = ExerciseDefinition(name: "Bench Press", muscleGroup: "Chest")
        context.insert(benchDef)
        let manualBench = log(e1rmManual, reps: 5, weight: 100, completed: false)
        manualBench.exerciseName = "Bench Press"
        manualBench.exerciseDefinition = benchDef
        let manualSets = WorkoutStatistics.confirmedStrengthSets(in: e1rmManual)
        let manual1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(from: manualSets, targetUnit: "kg")
        // 100 * (1 + 5/30) = 116.666...
        try check(abs((manual1RM["bench press"] ?? 0) - (100.0 * (1.0 + 5.0 / 30.0))) < 0.01,
                  "unchecked manual strength set contributes to Est. 1RM")

        // Checked planned set prescribing 100 kg but recording 60 kg x 5 -> 70 kg Est. 1RM
        let e1rmPlanned = session("Planned 1RM")
        e1rmPlanned.plannedSessionID = UUID()
        let plannedSquat = log(e1rmPlanned, reps: 5, weight: 100, completed: true)
        plannedSquat.exerciseName = "Barbell Back Squat"
        plannedSquat.actualReps = 5
        plannedSquat.actualWeight = 60
        let uncheckedPlanned = log(e1rmPlanned, reps: 5, weight: 200, completed: false)
        uncheckedPlanned.exerciseName = "Barbell Back Squat"
        let zeroActualPlanned = log(e1rmPlanned, reps: 5, weight: 250, completed: true)
        zeroActualPlanned.exerciseName = "Barbell Back Squat"
        zeroActualPlanned.actualReps = 0
        zeroActualPlanned.actualWeight = 0
        let planned1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: e1rmPlanned),
            targetUnit: "kg"
        )
        try check(abs((planned1RM["barbell back squat"] ?? 0) - 70.0) < 0.01,
                  "checked planned set uses explicit actuals and never falls back to target or unchecked sets")

        // Unilateral set uses per-side reps (60 kg x 5 per side -> 70 kg, NOT 80 kg)
        let e1rmUnilateral = session("Unilateral 1RM")
        let unilateralRow = log(e1rmUnilateral, reps: 5, weight: 60, completed: false)
        unilateralRow.weightUnit = "kgs"
        unilateralRow.exerciseName = "Dumbbell Rows"
        unilateralRow.isIsolated = true
        let unilateral1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: e1rmUnilateral),
            targetUnit: "kg"
        )
        try check(abs((unilateral1RM["dumbbell rows"] ?? 0) - 70.0) < 0.01,
                  "unilateral Est. 1RM uses per-limb reps and unit aliases")

        // Assistance load basis excluded; high reps capped at 12 (100 kg x 30 -> 140 kg, not 200 kg)
        let e1rmEdge = session("Edge 1RM")
        let assisted = log(e1rmEdge, reps: 8, weight: 30, completed: false)
        assisted.exerciseName = "Cable Row"
        assisted.loadBasis = "assistance"
        let highRep = log(e1rmEdge, reps: 30, weight: 100, completed: false)
        highRep.exerciseName = "Leg Press"
        let edge1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: e1rmEdge),
            targetUnit: "kg"
        )
        try check(edge1RM["cable row"] == nil,
                  "assistance load basis is excluded from Est. 1RM")
        try check(abs((edge1RM["leg press"] ?? 0) - 140.0) < 0.01,
                  "high-rep Epley estimate is capped at 12 reps to avoid inflation")

        // Mixed explicit load bases suppressed as ambiguous
        let e1rmMixed = session("Mixed Basis 1RM")
        let basisA = log(e1rmMixed, reps: 5, weight: 40, completed: false)
        basisA.exerciseName = "Dumbbell Press"
        basisA.loadBasis = "perImplement"
        let basisB = log(e1rmMixed, reps: 5, weight: 80, completed: false)
        basisB.exerciseName = "Dumbbell Press"
        basisB.loadBasis = "totalExternal"
        let mixed1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: e1rmMixed),
            targetUnit: "kg"
        )
        try check(mixed1RM["dumbbell press"] == nil,
                  "conflicting explicit load bases suppress ambiguous Est. 1RM")

        // Coach-style log with nil exerciseDefinition attributes via exerciseName
        let coachStyle = session("Coach Log 1RM")
        let coachLog = log(coachStyle, reps: 1, weight: 225, completed: false)
        coachLog.weightUnit = "lbs"
        coachLog.exerciseName = "Deadlifts"
        coachLog.exerciseDefinition = nil
        let coach1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: coachStyle),
            targetUnit: "lbs"
        )
        try check(abs((coach1RM["deadlifts"] ?? 0) - 225.0) < 0.01,
                  "1-rep Coach log without ExerciseDefinition link attributes by normalized name")

        // Mixed unspecified (nil) + explicit loadBasis is suppressed as ambiguous
        let mixedNil = session("Mixed Nil Basis 1RM")
        let nilBasisLog = log(mixedNil, reps: 5, weight: 100, completed: false)
        nilBasisLog.exerciseName = "Bicep Curls"
        nilBasisLog.loadBasis = nil
        let explicitBasisLog = log(mixedNil, reps: 5, weight: 40, completed: false)
        explicitBasisLog.exerciseName = "Bicep Curls"
        explicitBasisLog.loadBasis = "perImplement"
        let mixedNil1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: mixedNil),
            targetUnit: "kg"
        )
        try check(mixedNil1RM["bicep curls"] == nil,
                  "unspecified load basis mixed with explicit load basis suppresses ambiguous Est. 1RM")

        // Manual Assisted Pull-Ups without explicit loadBasis is still excluded from Est. 1RM
        let assistedNameSession = session("Assisted Name 1RM")
        let assistedByName = log(assistedNameSession, reps: 8, weight: 80, completed: false)
        assistedByName.exerciseName = "Assisted Pull-Ups"
        assistedByName.loadBasis = nil
        let assistedName1RM = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: assistedNameSession),
            targetUnit: "kg"
        )
        try check(assistedName1RM["assisted pull ups"] == nil,
                  "manual assisted exercise is excluded from Est. 1RM even when loadBasis is nil")

        // Unrealistic finite huge values (e.g. 1e20) are rejected before display formatting
        let hugeE1RM = session("Huge 1RM")
        let huge1RMLog = log(hugeE1RM, reps: 5, weight: 1e20, completed: false)
        huge1RMLog.exerciseName = "Squats"
        let hugeResult = WorkoutStatistics.estimatedOneRepMaxByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: hugeE1RM),
            targetUnit: "kg"
        )
        try check(hugeResult["squats"] == nil,
                  "out-of-range finite weights cannot produce overflow-trapping Est. 1RM values")

        // Confirmed history sets agree with WorkoutStatistics (planned unchecked excluded, explicit actuals used)
        let historyRows = WorkoutStatistics.confirmedHistorySets(
            in: e1rmPlanned,
            normalizedExerciseName: "barbell back squat"
        )
        try check(historyRows.count == 1 && historyRows.first?.summaryText == "5 reps @ \(60.0.formatted(.number.grouping(.never).precision(.fractionLength(1...3)))) kg",
                  "confirmed history sets use explicit planned actuals and omit unchecked or zero-actual targets")

        // Strength summary tracks both Est. 1RM and highest actual weight lifted independently
        let summarySession = session("Strength Summary")
        let highRepSet = log(summarySession, reps: 10, weight: 100, completed: false)
        highRepSet.exerciseName = "Incline Press"
        highRepSet.setNumber = 1
        let heavySet = log(summarySession, reps: 2, weight: 120, completed: false)
        heavySet.exerciseName = "Incline Press"
        heavySet.setNumber = 2
        let summaryByName = WorkoutStatistics.strengthSummaryByExercise(
            from: WorkoutStatistics.confirmedStrengthSets(in: summarySession),
            targetUnit: "kg"
        )
        // 100 * (1 + 10/30) = 133.333... > 120 * (1 + 2/30) = 128.0, while max actual weight is 120.0
        try check(abs((summaryByName["incline press"]?.estimatedOneRepMax ?? 0) - (100.0 * (1.0 + 10.0 / 30.0))) < 0.01,
                  "strength summary selects best Epley Est. 1RM across sets")
        try check(abs((summaryByName["incline press"]?.maxWeight ?? 0) - 120.0) < 0.01,
                  "strength summary selects highest actual weight lifted independently of Est. 1RM set")

        // Latest strength set returns most recent confirmed set (excluding current draft) by normalized name
        let olderSession = session("Older Bicep Session")
        olderSession.date = Date(timeIntervalSince1970: 1_799_000_000)
        let olderCurl = log(olderSession, reps: 12, weight: 25, completed: false)
        olderCurl.exerciseName = "Hammer Curls"
        olderCurl.weightUnit = "lbs"
        olderCurl.setNumber = 1

        let newerSession = session("Newer Bicep Session")
        newerSession.date = Date(timeIntervalSince1970: 1_800_500_000)
        let newerCurl1 = log(newerSession, reps: 10, weight: 30, completed: false)
        newerCurl1.exerciseName = "Hammer Curls"
        newerCurl1.weightUnit = "lbs"
        newerCurl1.setNumber = 1
        let newerCurl2 = log(newerSession, reps: 8, weight: 35, completed: false)
        newerCurl2.exerciseName = "hammer curls"
        newerCurl2.weightUnit = "lbs"
        newerCurl2.setNumber = 2
        let currentDraft = log(newerSession, reps: 0, weight: 0, completed: false)
        currentDraft.exerciseName = "Hammer Curls"
        currentDraft.weightUnit = "lbs"
        currentDraft.setNumber = 3

        let latestCurl = WorkoutStatistics.latestStrengthSet(
            forExerciseName: "Hammer Curls",
            excludingLogID: currentDraft.id,
            in: [newerSession, olderSession]
        )
        try check(latestCurl == WorkoutStatistics.LatestStrengthSet(reps: 8, weight: 35, weightUnit: "lbs"),
                  "latest strength set returns the highest-numbered confirmed set in the most recent session")
        let latestCurlExcludingSet2 = WorkoutStatistics.latestStrengthSet(
            forExerciseName: "Hammer Curls",
            excludingLogID: newerCurl2.id,
            in: [newerSession, olderSession]
        )
        try check(latestCurlExcludingSet2 == WorkoutStatistics.LatestStrengthSet(reps: 10, weight: 30, weightUnit: "lbs"),
                  "latest strength set excludes the active log ID when resolving previous hints")
        let latestNeverDone = WorkoutStatistics.latestStrengthSet(
            forExerciseName: "Never Performed Exercise",
            in: [newerSession, olderSession]
        )
        try check(latestNeverDone == nil,
                  "latest strength set returns nil when an exercise has no prior confirmed sets")

        // Set numbers restart when an exercise is repeated later in the same workout
        let repeatedSession = session("Repeated Rows")
        repeatedSession.date = Date(timeIntervalSince1970: 1_800_600_000)
        for (order, number, weight) in [(0, 1, 100.0), (0, 2, 100), (0, 3, 100), (2, 1, 65), (2, 2, 65)] {
            let row = log(repeatedSession, reps: 8, weight: weight, completed: false)
            row.exerciseName = "Repeated Row"
            row.weightUnit = "lbs"
            row.exerciseOrder = order
            row.setNumber = number
        }
        try check(WorkoutStatistics.latestStrengthSet(forExerciseName: "Repeated Row", in: [repeatedSession])
                    == WorkoutStatistics.LatestStrengthSet(reps: 8, weight: 65, weightUnit: "lbs"),
                  "latest strength set comes from the last block of a repeated exercise")

        // Add Set stays out of storage until it is saved
        let addSetSession = session("Add Set")
        let addSetBase = log(addSetSession, reps: 5, weight: 80, completed: true)
        addSetBase.exerciseName = "Paused Bench"
        addSetBase.setNumber = 1
        addSetBase.exerciseOrder = 3
        addSetBase.durationSeconds = 20
        addSetBase.isIsolated = true
        try context.save()
        let timedTemplate = try templates.createTemplateFromWorkout(session: addSetSession, context: context)
        let timedReplay = try templates.createWorkoutFromTemplate(template: timedTemplate, context: context)
        let replayedSet = timedReplay.exerciseLogs?.first
        try check(replayedSet?.isCardio == false && replayedSet?.weight == 80 && replayedSet?.reps == 5 &&
                  replayedSet?.durationSeconds == 20 && replayedSet?.isIsolated == true,
                  "timed unilateral strength keeps load, per-side reps and time on replay")
        context.delete(timedReplay)
        try context.save()
        let addSetRows = { try context.fetch(FetchDescriptor<ExerciseLog>()).filter { $0.exerciseName == "Paused Bench" } }
        let addSetDraft = NewSetDraft(following: [addSetBase], in: addSetSession)
        try check(addSetDraft != nil, "a set can be added after an existing one")
        let draft = addSetDraft!
        try context.save()
        try check(try addSetRows().count == 1 && addSetSession.exerciseLogs?.count == 1 && draft.log.modelContext == nil,
                  "an unfinished added set is never stored, even when something else saves")
        draft.log.reps = 6
        try check(!draft.save(in: context, save: { _ in false }), "a failed save is reported")
        try context.save()
        try check(try addSetRows().count == 1 && addSetSession.exerciseLogs?.count == 1,
                  "a failed added set leaves nothing behind")
        try check(draft.save(in: context, save: { (try? $0.save()) != nil }), "the same draft can be retried")
        let addedSet = try addSetRows().first { $0.setNumber == 2 }
        try check(try addSetRows().count == 2 && addSetSession.exerciseLogs?.count == 2
                    && addedSet?.reps == 6 && addedSet?.weight == 80 && addedSet?.durationSeconds == 20
                    && addedSet?.exerciseOrder == 3 && addedSet?.isIsolated == true && addedSet?.isCompleted == false
                    && addedSet?.workoutSession?.id == addSetSession.id,
                  "a saved added set keeps its edits and the copied details")

        // MARK: - @MainActor vs nonisolated background parity across every fixture above
        try context.save()
        let liveSessions = try context.fetch(FetchDescriptor<WorkoutSession>())
        try check(liveSessions.count >= 20, "parity covers every persisted statistics fixture")
        for fixture in liveSessions {
            let mainPrints = WorkoutStatistics.mainActorMeasurementFingerprints(in: fixture)
            let backgroundPrints = WorkoutStatistics.backgroundMeasurementFingerprints(in: fixture)
            try check(mainPrints == backgroundPrints,
                      "MainActor and nonisolated measurements agree for \(fixture.title)")
            try check(Self.strengthProjection(mainPrints, logs: fixture.exerciseLogs ?? [])
                        == Self.strengthProjection(WorkoutStatistics.confirmedStrengthSets(in: fixture)),
                      "nonisolated confirmed strength sets match MainActor measurements for \(fixture.title)")
        }

        // Same store read on the MainActor and on a detached background context (as the picker does).
        let mainReader = ModelContext(container)
        mainReader.autosaveEnabled = false
        let mainSnapshot = Self.paritySnapshot(sessions: try mainReader.fetch(FetchDescriptor<WorkoutSession>()))
        let mainActorFingerprints = Dictionary(uniqueKeysWithValues: try mainReader.fetch(FetchDescriptor<WorkoutSession>()).map {
            ($0.id, WorkoutStatistics.mainActorMeasurementFingerprints(in: $0))
        })
        let backgroundBox = ParityResultBox()
        let finished = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let backgroundContext = ModelContext(container)
            backgroundContext.autosaveEnabled = false
            let sessions = (try? backgroundContext.fetch(FetchDescriptor<WorkoutSession>())) ?? []
            backgroundBox.store(Self.paritySnapshot(sessions: sessions))
            finished.signal()
        }
        finished.wait()
        let backgroundSnapshot = backgroundBox.value
        try check(backgroundSnapshot != nil && backgroundSnapshot?.fingerprints.count == mainSnapshot.fingerprints.count,
                  "background context reads every fixture session")
        try check(backgroundSnapshot?.fingerprints[repeated.id] == [],
                  "a reloaded copy of unchecked targets must have no recorded measurements")
        try check(backgroundSnapshot?.fingerprints == mainSnapshot.fingerprints,
                  "background-context measurements equal MainActor-context measurements")
        try check(backgroundSnapshot?.fingerprints == mainActorFingerprints,
                  "background measurements equal the @MainActor confirmedLogs projection")
        try check(backgroundSnapshot?.strengthSets == mainSnapshot.strengthSets,
                  "background confirmed strength sets equal MainActor-context strength sets")
        for unit in ["kg", "lbs"] {
            try check(backgroundSnapshot?.oneRepMax[unit] == mainSnapshot.oneRepMax[unit],
                      "background Est. 1RM equals MainActor Est. 1RM in \(unit)")
        }

        // The picker reads stored columns instead of models. Both must find the same distinct sets.
        func storedStrengthMatches() throws -> Bool {
            guard let stored = try ExerciseCatalogStrength.storedSets(in: container) else { return false }
            let models = try ExerciseCatalogStrength.modelSets(in: container)
            func distinct(_ sets: [WorkoutStatistics.ConfirmedStrengthSet]) -> Set<[String]> {
                Set(sets.map { [$0.normalizedExerciseName, "\($0.reps)", "\($0.weight.bitPattern)", $0.weightUnit, "\($0.loadBasis ?? "nil")"] })
            }
            return !models.isEmpty && distinct(stored) == distinct(models)
        }
        try check(try storedStrengthMatches(), "stored columns give the picker the same sets as the models")
        let watch = session("Watch sets", status: .completed)
        watch.completionProvenance = WatchSyncSchema.watchProvenance
        _ = log(watch, reps: 4, weight: 167, completed: false)
        _ = log(watch, reps: 4, weight: 163, completed: true)
        try context.save()
        let watchWeights = try ExerciseCatalogStrength.storedSets(in: container)?
            .filter { $0.reps == 4 && [163, 167].contains($0.weight) }.map(\.weight)
        try check(watchWeights == [163] && storedStrengthMatches(),
                  "the stored picker and model reads count only checked Watch sets")
        let identicalSets = session("Identical Sets")
        for _ in 0..<50 { _ = log(identicalSets, reps: 5, weight: 61) }
        try context.save()
        let identicalRows = try ExerciseCatalogStrength.storedSets(in: container)?.filter { $0.reps == 5 && $0.weight == 61 }
        try check(identicalRows?.count == 1, "fifty identical sets are read once")
        identicalSets.exerciseLogs?.first?.weight = 62
        try check(try ExerciseCatalogStrength.storedSets(in: container)?.contains { $0.weight == 62 } == false,
                  "the picker ignores an edit that is not saved")
        try context.save()
        try check(try ExerciseCatalogStrength.storedSets(in: container)?.contains { $0.weight == 62 } == true
                    && storedStrengthMatches(), "the picker sees an edit as soon as it is saved")

        // ExerciseLogRemoval: a failed delete never leaves a pending delete or half-applied edit
        // queued on the shared context, and never discards unrelated pending edits.
        let removalSession = session("Removal Fixture")
        let removalTarget = log(removalSession, reps: 6, weight: 20)
        let removalNeighbor = log(removalSession, reps: 3, weight: 15)
        try context.save()
        removalNeighbor.notes = "Unrelated pending edit"
        var removalSaveCalls = 0
        let failedRemoval = ExerciseLogRemoval.remove(removalTarget, in: context) { ctx in
            removalSaveCalls += 1
            return removalSaveCalls == 1 ? (try? ctx.save()) != nil : false
        }
        try check(!failedRemoval && removalSaveCalls == 2,
                  "failed delete save reports failure after flushing unrelated edits first")
        try check(!context.hasChanges, "failed delete leaves nothing queued on the shared context")
        try check(!removalTarget.isDeleted && removalTarget.workoutSession?.id == removalSession.id
                    && (removalSession.exerciseLogs ?? []).contains { $0.id == removalTarget.id },
                  "failed delete restores the log and its session membership")
        try context.save()
        let removalTargetID = removalTarget.id, removalNeighborID = removalNeighbor.id
        let removalFresh = ModelContext(container)
        let freshLogs = try removalFresh.fetch(FetchDescriptor<ExerciseLog>())
        try check(freshLogs.contains { $0.id == removalTargetID && $0.workoutSession?.id == removalSession.id },
                  "failed delete followed by a real save keeps the log persisted")
        try check(freshLogs.first { $0.id == removalNeighborID }?.notes == "Unrelated pending edit",
                  "failed delete never discards an unrelated pending edit")
        removalNeighbor.notes = "Second pending edit"
        let failedFlush = ExerciseLogRemoval.remove(removalTarget, in: context) { _ in false }
        try check(!failedFlush && !removalTarget.isDeleted && removalTarget.workoutSession?.id == removalSession.id,
                  "a failed flush stops before the log is detached or deleted")
        try context.save()
        let removed = ExerciseLogRemoval.remove(removalTarget, in: context) { (try? $0.save()) != nil }
        let afterRemoval = try ModelContext(container).fetch(FetchDescriptor<ExerciseLog>())
        try check(removed && !afterRemoval.contains { $0.id == removalTargetID }
                    && afterRemoval.first { $0.id == removalNeighborID }?.notes == "Second pending edit",
                  "a successful removal deletes only the target log")

        do {
            let duplicate = session("Duplicate IDs in one session")
            let row = log(duplicate, reps: 5, weight: 20)
            let press = log(duplicate, reps: 8, weight: 10)
            row.exerciseName = "Row"
            press.exerciseName = "Press"
            press.id = row.id
            try context.save()
            let summary = WorkoutStatistics.breakdown(for: duplicate, unit: "kg")
            try check(summary.totalVolume == 180 && summary.exercises.first { $0.name == "Press" }?.volume == 80 &&
                      summary.exercises.first { $0.name == "Row" }?.volume == 100, "per-exercise totals use physical sets")
            let survivorID = press.persistentModelID
            try check(ExerciseLogRemoval.remove(row, in: context) { (try? $0.save()) != nil }, "duplicate log removal saves")
            let reread = try ModelContext(container).fetch(FetchDescriptor<ExerciseLog>()).first { $0.persistentModelID == survivorID }
            try check(reread?.workoutSession?.id == duplicate.id, "a duplicate survives removal of its sibling in the same workout")
            let extreme = session("Unrepresentable duration")
            _ = log(extreme, type: "cardio", duration: Int.max)
            try check(WorkoutStatistics.confirmedHistorySets(in: extreme, normalizedExerciseName: "fixture").isEmpty,
                      "an unrepresentable duration is skipped safely")
        }

        do {
            let conversation = AIConversation(mode: "plan", goal: "strength", prompt: "", response: """
                ### Day 1: Upper
                - QA Training Press: 3x8 @ 100 lbs
                - QA Training Row - 4 sets of 6 reps
                """, model: "fixture", structuredPlanJSON: "invalid")
            let plans = try templates.createTemplatesFromPlan(conversation: conversation, context: context, preferredUnit: "kg")
            let rows = plans.first?.exercises?.sorted { $0.order < $1.order } ?? []
            try check(rows.count == 2 && rows[0].suggestedWeight == 45 && rows[0].weightUnit == "kg" &&
                      rows[1].sets == 4 && rows[1].reps == 6, "convert pounds before rounding and preserve markdown separators")
            guard let original = plans.first else { throw Failure.failed("missing markdown plan") }
            let duplicate = WorkoutTemplate(title: "Retained copy", aiPlanHash: original.aiPlanHash, aiDayIndex: original.aiDayIndex)
            context.insert(duplicate)
            try context.save()
            do {
                _ = try templates.createTemplatesFromPlan(conversation: conversation, context: context, preferredUnit: "lbs")
                throw Failure.failed("ambiguous restored templates must reject replacement")
            } catch let error as CocoaError where error.code == .fileReadCorruptFile {}
            try check(duplicate.title == "Retained copy" && original.exercises?.count == 2 && rows[0].weightUnit == "kg",
                      "ambiguous template lookup preserves both copies")
            context.delete(duplicate)
            try context.save()
            #if canImport(FoundationModels)
            conversation.structuredPlanJSON = """
                {"title":"Plan","unit":"kg","guidance":"","overview":"","weeks":[{"title":"W","days":[
                {"title":"Mon","type":"strengthUpper","items":[
                {"name":"QA Press","sets":3,"reps":8,"suggestedWeight":"42"},
                {"name":"QA Row","sets":3,"reps":8,"suggestedWeight":"25lbs"},
                {"name":"QA Curl","sets":3,"reps":8,"suggestedWeight":"2.5 KG per side"},
                {"name":"QA Fly","sets":3,"reps":8,"suggestedWeight":".5 kg"},
                {"name":"QA Dip","sets":3,"reps":8,"suggestedWeight":"20 kg – 25 kg"},
                {"name":"QA Squat","sets":3,"reps":8,"suggestedWeight":"70% of 1RM"},
                {"name":"QA Raise","sets":3,"reps":8,"suggestedWeight":"20–25 lbs"},
                {"name":"QA Pull","sets":3,"reps":8,"suggestedWeight":"2x20 kg"}]}]}]}
                """
            let structured = try templates.createTemplatesFromPlan(conversation: conversation, context: context)
            let loads = structured.first?.exercises?.sorted { $0.order < $1.order } ?? []
            try check(loads.map(\.suggestedWeight) == [42, 25, 2.5, 0.5, nil, nil, nil, nil],
                      "percentages, ranges and set prescriptions are not literal weights")
            try check(loads.prefix(3).map(\.weightUnit) == ["kg", "lbs", "kg"],
                      "use the plan unit only when a weight omits its unit")
            #endif
            let before = try context.fetchCount(FetchDescriptor<WorkoutSession>())
            let failing = WorkoutTemplateService { _ in throw CocoaError(.fileWriteNoPermission) }
            do {
                _ = try failing.createWorkoutFromTemplate(template: template, context: context)
                throw Failure.failed("template start must propagate a failed save")
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
            try context.save()
            try check(try ModelContext(container).fetchCount(FetchDescriptor<WorkoutSession>()) == before,
                      "a failed workout start cannot be committed later")
        }

        do {
            let runSession = session("Share Fixture")
            let set = log(runSession, type: "cardio")
            set.distance = 300
            set.distanceUnit = "m"
            try context.save()
            let sharing = WorkoutSharingService.shared
            var payload = sharing.convertToShared(runSession)
            var earlier = payload.exercises[0]
            earlier.id = UUID()
            earlier.order = SharedWorkoutLimits.maxExercises - 1
            payload.exercises[0].order = 7
            payload.exercises.append(earlier)
            let ordinary = try payload.sanitizedForImport()
            try check(ordinary.exercises.map(\.order) == [7, earlier.order], "preserve valid sparse order values")
            payload.exercises[0].order = Int.max
            let sanitized = try payload.sanitizedForImport()
            try check(sanitized.exercises.first?.sets.first?.distance == 0.3 &&
                      sanitized.exercises.first?.sets.first?.distanceUnit == "km",
                      "the import boundary converts meters")
            try check(sanitized.exercises.map(\.order) == [1, 0],
                      "same-name blocks retain distinct, bounded positions in their original relative order")
            let hold = SharedExerciseSet(id: UUID(), setNumber: 1, reps: 3, weight: 20, weightUnit: "kg")
            var strength = SharedExercise(id: UUID(), name: "Hold", order: 0, type: "strength", sets: [hold])
            try check(strength.fitsLegacyPrecision, "allow a lossless legacy strength match")
            strength.sets[0].durationSeconds = 30
            try check(!strength.fitsLegacyPrecision, "a legacy untimed strength match would discard the timer")
            guard let firstURL = sharing.exportWorkout(session: runSession) else { throw Failure.failed("first export") }
            defer { try? FileManager.default.removeItem(at: firstURL) }
            runSession.notes = "Changed version"
            guard let secondURL = sharing.exportWorkout(session: runSession) else { throw Failure.failed("second export") }
            defer { try? FileManager.default.removeItem(at: secondURL) }
            let original = try sharing.parseWorkoutFile(url: firstURL)
            try check(firstURL != secondURL && original.notes == "Retain", "same-title exports retain separate payloads")
            try check(firstURL.pathExtension == "paceandplates", "export a registered workout file")
            let legacyData = Data("""
                {"id":"\(UUID())","title":"Press","date":0,"exercises":[
                  {"id":"\(UUID())","name":"Press","order":0,"type":"strength","sets":[
                    {"id":"\(UUID())","setNumber":1,"reps":7,"weight":80,"weightUnit":"kg"}]}]}
                """.utf8)
            for suffix in ["paceplate", "ppworkout"] {
                let legacy = directory.appendingPathComponent("legacy.\(suffix)")
                try legacyData.write(to: legacy)
                let reopened = try sharing.parseWorkoutFile(url: legacy)
                try check(reopened.exercises.first?.sets.first?.displayRepsText == "7 reps",
                          "read a .\(suffix) workout from before per-side reps")
            }
            strength.sets[0].isIsolated = true
            let isolated = try JSONDecoder().decode(SharedExercise.self, from: JSONEncoder().encode(strength))
            try check(isolated.sets.first?.displayRepsText == "3 x 2", "preserve per-side reps on new exports")
            let oversized = directory.appendingPathComponent("large.paceplate")
            try Data(count: SharedWorkoutLimits.maxPayloadBytes + 1).write(to: oversized)
            do {
                _ = try sharing.parseWorkoutFile(url: oversized)
                throw Failure.failed("oversized input reached the decoder")
            } catch SharedWorkoutImportError.payloadTooLarge { count += 1 }
        }

        // Recognized external load bases (picker Est. 1RM gate for bodyweight movements).
        for basis in ["totalExternal", "perImplement", "addedToBodyweight", " TotalExternal "] {
            try check(WorkoutStatistics.isRecognizedExternalLoadBasis(basis), "\(basis) is a recognized external load basis")
        }
        for basis in [nil, "", "assistance", "bodyweight", "bogus"] as [String?] {
            try check(!WorkoutStatistics.isRecognizedExternalLoadBasis(basis),
                      "\(basis ?? "nil") is not a recognized external load basis")
        }

        #if os(iOS) || PACE_CATALOG_HOST_CHECKS
        // Catalog metadata and Coach catalog choices. Compiled into the app's Debug build; on the
        // host these need ExerciseCatalogMetadata/Resolver and CoachPlanValidator in the compile set.
        try check(!ExerciseCatalogMetadata.usesBodyweightPrefill(name: "Cable Crunch", muscleGroup: "Core"),
                  "Cable Crunch (cable) never prefills body weight")
        for name in ["Push Up", "Push-Ups", "Pull-Ups", "Wall Sits", "Plank"] {
            try check(ExerciseCatalogMetadata.usesBodyweightPrefill(name: name), "\(name) prefills body weight")
        }
        for name in ["Assisted Pull-Ups", "Assisted Dips"] {
            try check(!ExerciseCatalogMetadata.usesBodyweightPrefill(name: name, equipmentOverride: .bodyweight),
                      "\(name) never prefills body weight")
        }
        try check(!ExerciseCatalogMetadata.usesBodyweightPrefill(name: "Burpees", muscleGroup: "Cardio")
                    && !ExerciseCatalogMetadata.usesBodyweightPrefill(name: "Burpees"),
                  "cardio bodyweight entries never prefill body weight")
        try check(!ExerciseCatalogMetadata.isUsableExerciseName("---") && !ExerciseCatalogMetadata.isUsableExerciseName("!!!")
                    && !ExerciseCatalogMetadata.isUsableExerciseName("   ") && ExerciseCatalogMetadata.isUsableExerciseName("Row 2"),
                  "punctuation-only exercise names are rejected")
        try check(ExerciseCatalogMetadata.launchSynonymMerge(forName: "rows", muscleGroup: "Back") == nil
                    && ExerciseCatalogMetadata.launchSynonymMerge(forName: "Rows", muscleGroup: "Back") != nil
                    && ExerciseCatalogMetadata.launchSynonymMerge(forName: " Rows ", muscleGroup: "Back") != nil
                    && ExerciseCatalogMetadata.launchSynonymMerge(forName: "Rows", muscleGroup: "Chest") == nil,
                  "launch synonym merge matches exact trimmed name and exact group only")

        for name in ["Abductor", "Seated Abductor", "Outer Thigh", "Leg Abductor"] {
            let art = ExerciseCatalogMetadata.resolve(name: name, muscleGroup: "Other")
            try check(art.equipment == .machine && art.illustration == .hipAbduction, "\(name) maps to Legs hip abduction machine")
            try check(ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: "Other") == "Legs"
                        && ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: "Shoulders") == "Legs",
                      "\(name) displays under Legs even if stored under Other or Shoulders")
        }
        for name in ["Adductor", "Seated Adductor", "Inner Thigh", "Leg Adductor"] {
            let art = ExerciseCatalogMetadata.resolve(name: name, muscleGroup: "Other")
            try check(art.equipment == .machine && art.illustration == .hipAdduction, "\(name) maps to Legs hip adduction machine")
            try check(ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: "Other") == "Legs"
                        && ExerciseCatalogMetadata.displayMuscleGroup(name: name, storedGroup: "Delts") == "Legs",
                      "\(name) displays under Legs even if stored under Other or Delts")
        }
        try check(ExerciseCatalogMetadata.resolve(name: "Dumbbell Shoulder Abduction", muscleGroup: "Shoulders").illustration == .lateralRaise,
                  "shoulder abduction never maps to seated hip abduction")
        try check(ExerciseCatalogMetadata.resolve(name: "Glute Ham Raise", muscleGroup: "").illustration == .gluteHamRaise
                    && ExerciseCatalogMetadata.displayMuscleGroup(name: "Glute Ham Raise", storedGroup: "") == "Legs",
                  "Glute Ham Raise has a dedicated supported knee-flexion demo in Legs")
        try check(ExerciseCatalogMetadata.resolve(name: "Nordic Curl", muscleGroup: "").illustration == .nordicCurl
                    && ExerciseCatalogMetadata.displayMuscleGroup(name: "Nordic Curl", storedGroup: "") == "Legs",
                  "Nordic Curl shows the kneeling version in Legs")
        try check(ExerciseCatalogMetadata.resolve(name: "Bench Dips", muscleGroup: "").illustration == .benchDip,
                  "Bench Dips uses bench support")
        try check(ExerciseCatalogMetadata.resolve(name: "DB Step Up", muscleGroup: "") == (.dumbbell, .stepUp),
                  "DB Step Up resolves dumbbell step-up")
        try check(ExerciseCatalogMetadata.displayMuscleGroup(name: "Back Squat - Set 1", storedGroup: "") == "Legs"
                    && ExerciseCatalogMetadata.resolve(name: "Back Squat - Set 1", muscleGroup: "") == (.barbell, .backSquat),
                  "template set suffixes resolve to the base exercise")

        let benchID = UUID()
        let inlineChoice = CoachCatalogChoice.choice(definitionID: benchID, name: "Bench Press", existing: [])
        try check(inlineChoice.key == benchID.uuidString && inlineChoice.catalogExerciseId == benchID.uuidString
                    && inlineChoice.equipment.isEmpty, "new Coach catalog choice never carries local equipment tags")
        var authoredBench = inlineChoice
        authoredBench.equipment = ["Barbell"]
        let phase = CoachPhase(title: "Phase 1", advanceMode: .scheduled)
        let pattern = CoachWeekPattern(title: "Week pattern 1")
        var coachDocument = CoachPlanDocument(title: "Fixture", goal: "Strength", phases: [phase],
                                              weekPatterns: [pattern], weeks: [.init(phaseId: phase.id, weekPatternId: pattern.id)])
        let strengthSet = CoachStrengthSet(role: .working, target: .reps(min: 8, max: 12))
        coachDocument.sessionTemplates.append(.strength(.init(title: "A", exercises: [
            .init(exercise: authoredBench, prescriptionBasis: .total, loadBasis: .totalExternal, sets: [strengthSet])
        ])))
        let catalogChoice = CoachCatalogChoice.choice(definitionID: benchID, name: "Bench Press",
                                                      existing: CoachCatalogChoice.authoredChoices(in: coachDocument))
        try check(catalogChoice == authoredBench, "catalog pick reuses the program's authored choice verbatim")
        coachDocument.sessionTemplates.append(.strength(.init(title: "B", exercises: [
            .init(exercise: catalogChoice, prescriptionBasis: .total, loadBasis: .totalExternal, sets: [strengthSet],
                  substitutions: [CoachCatalogChoice.choice(definitionID: benchID, name: "Bench Press",
                                                            existing: CoachCatalogChoice.authoredChoices(in: coachDocument))])
        ])))
        // The app bundle carries the schema; the host run reads it from the source tree.
        let schemaURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Coach/coach-plan-v1.schema.json")
        let validator = CoachPlanValidator(schemaData: try? Data(contentsOf: schemaURL))
        var validationIssues: [CoachValidationIssue] = []
        do { _ = try validator.validate(coachDocument) } catch let error as CoachValidationError { validationIssues = error.issues }
        try check(validationIssues.isEmpty,
                  "mixing inline and catalog choices for one definition validates with no key conflicts: \(validationIssues.map(\.message))")
        // Control: the old behavior (a fresh choice ignoring the authored equipment) is flagged.
        var leakingDocument = coachDocument
        leakingDocument.sessionTemplates.append(.strength(.init(title: "C", exercises: [
            .init(exercise: inlineChoice, prescriptionBasis: .total, loadBasis: .totalExternal, sets: [strengthSet])
        ])))
        var leakingIssues: [CoachValidationIssue] = []
        do { _ = try validator.validate(leakingDocument) } catch let error as CoachValidationError { leakingIssues = error.issues }
        try check(leakingIssues.contains { $0.path.hasSuffix(".key") }, "conflicting choices under one key are still rejected")
        #endif

        return count
    }

    // MARK: - Parity helpers

    private struct StrengthKey: Hashable, Sendable {
        let name: String
        let reps: Int
        let weightBits: UInt64
        let unit: String
    }

    private struct ParitySnapshot: Equatable, Sendable {
        var fingerprints: [UUID: [String]]
        var strengthSets: [UUID: [StrengthKey: Int]]
        var oneRepMax: [String: [String: Double]]
    }

    private final class ParityResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: ParitySnapshot?
        func store(_ snapshot: ParitySnapshot) { lock.lock(); stored = snapshot; lock.unlock() }
        var value: ParitySnapshot? { lock.lock(); defer { lock.unlock() }; return stored }
    }

    /// Home keeps only recent rows in its live queries. Its answers must match a
    /// walk over the whole history, and a short streak must not load that history.
    @MainActor private static func checkHomeHistory(directory: URL, schema: Schema,
                                                    check: (Bool, String) throws -> Void) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12))!
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: now)! }
        func store(_ name: String) throws -> ModelContext {
            let configuration = ModelConfiguration(name, schema: schema,
                url: directory.appendingPathComponent("\(name).store"), cloudKitDatabase: .none)
            let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
            context.autosaveEnabled = false
            return context
        }
        func home(_ context: ModelContext, weekly: Bool = false) throws -> Int {
            try StreakService.homeStreak(using: context, weekly: weekly, now: now, calendar: calendar)
        }

        let live = try store("home-streak")
        try check(try home(live) == 0 && home(live, weekly: true) == 0, "an empty history has no streak")
        try check(HomeHistory.repeatableWorkout(recent: [], context: live) == nil, "an empty history has nothing to repeat")
        for offset in [1, -1, -1, -2, -4, -8, -21] {
            live.insert(RunningSession(date: day(offset), distance: 2, duration: 600))
        }
        let practice = WorkoutSession(date: now, title: "Practice")
        practice.completionProvenance = "planned_workout"
        let set = ExerciseLog(reps: 3, weight: 0, weightUnit: "kg", exerciseName: "Back Flip Hold")
        live.insert(practice); live.insert(set)
        set.workoutSession = practice
        try live.save()
        try check(try home(live) == 2, "ignore tomorrow and unchecked plans, count duplicate days once across DST")
        set.isCompleted = true
        try check(try home(live) == 3, "today's completed session extends yesterday's live streak")
        try check(try home(live, weekly: true) == 4, "Monday-based weekly streak combines activities within each week")

        let expired = try store("home-expired")
        expired.insert(RunningSession(date: day(-2), distance: 2, duration: 600))
        try expired.save()
        try check(try home(expired) == 0, "a past streak expires after missing yesterday and today")

        let long = try store("home-long")
        let route = Data(repeating: 7, count: 40_000)
        for offset in 0..<91 { long.insert(RunningSession(date: day(-offset), distance: 2, duration: 600, locations: route)) }
        for offset in 0..<200 { long.insert(WorkoutSession(date: day(-93 - offset), executionStatus: .legacyRecorded)) }
        try long.save()
        let reader = ModelContext(long.container)
        try check(try home(reader) == 91, "live streaks extend beyond the first window")
        try check(try home(reader, weekly: true) == 43, "a weekly streak continues from runs into older workouts")
        // Home recounts after every save, so a recount must not keep its workouts in memory.
        weak var counted: ExerciseLog?
        try autoreleasepool {
            let recount = ModelContext(live.container)
            let sets = try recount.fetch(FetchDescriptor<WorkoutSession>()).flatMap { $0.exerciseLogs ?? [] }
            _ = try home(recount) // Today has only a workout, so its sets are read.
            counted = sets.first
            try check(counted != nil, "the recount fixture has a live set")
        }
        try check(counted == nil, "a streak recount frees its workouts and sets")
        var loaded = 0
        _ = try StreakService.homeStreak(using: reader, weekly: false, now: now, calendar: calendar) { loaded += $0 }
        try check(loaded < 20, "a streak must stop loading workouts at its first gap, but loaded \(loaded) of 200")
        loaded = 0
        let rested = day(120)
        try check(try StreakService.homeStreak(using: reader, weekly: false, now: rested, calendar: calendar) { loaded += $0 } == 0
                  && loaded == 0, "an expired streak must not read older history")
        try check(try long.fetch(HomeHistory.latestRun).count == 1
                  && long.fetch(HomeHistory.latestWorkout).count == 1
                  && long.fetch(HomeHistory.recentWorkouts).count == HomeHistory.recentWorkoutCount
                  && HomeHistory.latestWeights.fetchLimit == 2, "Home's live queries stay bounded")

        // Dates cluster on few days and boundaries so ties, gaps and long streaks all occur.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ bound: Int) -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(bound))
        }
        for round in 0..<12 {
            let context = try store("home-random-\(round)")
            let span = [1, 3, 12, 60, 400][random(5)]
            func date() -> Date {
                if random(40) == 0 { return [Date.distantPast, .distantFuture][random(2)] }
                let start = calendar.startOfDay(for: day(3 - random(span + 3)))
                return start.addingTimeInterval([0, -0.001, 3600, 43_200][random(4)])
            }
            for index in 0..<random(160) {
                context.insert(RunningSession(date: date(), distance: Double(index), duration: 60, locations: route))
            }
            for index in 0..<random(160) {
                let session = WorkoutSession(date: date(), title: "\(index)",
                    executionStatus: [.legacyRecorded, .completed, .canceled][random(3)])
                if random(3) == 0 { session.completionProvenance = "planned_workout" }
                context.insert(session)
                guard random(2) == 0 else { continue }
                let log = ExerciseLog(reps: random(3), weight: 20, exerciseName: "Squat", isCompleted: random(2) == 0)
                context.insert(log)
                log.workoutSession = session
            }
            for index in 0..<random(60) { context.insert(WeightEntry(date: date(), weight: Double(index))) }
            try context.save()
            for _ in 0..<4 {
                let full = ModelContext(context.container), page = ModelContext(context.container)
                let runs = try full.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
                let workouts = try full.fetch(FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
                let weights = try full.fetch(FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
                for weekly in [false, true] {
                    let expected = liveStreak(runs: runs, workouts: workouts, weekly: weekly, now: now, calendar: calendar)
                    try check(try home(page, weekly: weekly) == expected, "random history \(round) keeps its streak")
                }
                let start = calendar.startOfDay(for: day(-6))
                let recent = try page.fetch(HomeHistory.recentWorkouts)
                try check(recent.map(\.id) == workouts.prefix(HomeHistory.recentWorkoutCount).map(\.id)
                          && page.fetch(HomeHistory.latestWorkout).first?.id == workouts.first?.id
                          && page.fetch(HomeHistory.latestRun).first?.id == runs.first?.id
                          && page.fetch(HomeHistory.latestWeights).map(\.id) == weights.prefix(2).map(\.id)
                          && page.fetch(HomeHistory.workouts(since: start)).map(\.id) == workouts.prefix { $0.date >= start }.map(\.id)
                          && page.fetch(HomeHistory.runs(since: start)).map(\.id) == runs.prefix { $0.date >= start }.map(\.id)
                          && page.fetch(HomeHistory.weights(since: start)).map(\.id) == weights.prefix { $0.date >= start }.map(\.id)
                          && HomeHistory.repeatableWorkout(recent: recent, context: page)?.id
                              == workouts.first { !($0.exerciseLogs ?? []).isEmpty }?.id,
                          "random history \(round) keeps Home's rows and their order")
                for run in runs where random(5) == 0 { full.delete(run) }
                for workout in workouts where random(5) == 0 {
                    if random(2) == 0 { workout.date = date() } else { workout.exerciseLogs?.forEach(full.delete) }
                }
                try full.save()
            }
            try check(try context.fetch(FetchDescriptor<RunningSession>()).allSatisfy { $0.locations == route },
                      "counting a streak leaves every route in place")
        }
    }

    /// Home's streak is recounted off the main thread after each change, so it
    /// must keep up during a stream of saves and always end on the last one.
    @MainActor static func runHomeRefresh() async throws -> Int {
        var checks = 0
        func check(_ value: Bool, _ message: String) throws {
            checks += 1
            guard value else { throw Failure.failed(message) }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("home-refresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let types: [any PersistentModel.Type] = [ExerciseDefinition.self, WorkoutSession.self, ExerciseLog.self,
                                                 RunningSession.self, WeightEntry.self]
        let schema = Schema(types), url = directory.appendingPathComponent("home.store")
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration("home", schema: schema, url: url, cloudKitDatabase: .none)])
        let context = ModelContext(container)
        func request(weekly: Bool = false) -> HomeStreakCounter.Request {
            .init(container: container, weekly: weekly, today: Calendar.current.startOfDay(for: Date()))
        }
        func addDay(_ offset: Int) throws {
            context.insert(RunningSession(date: Calendar.current.date(byAdding: .day, value: -offset, to: Date())!,
                                          distance: 1, duration: 60))
            try context.save()
        }

        var changes = 0
        let subscription = HomeHistory.changes.sink { changes += 1 }
        defer { subscription.cancel() }
        func waitForChange(after seen: Int) async throws -> Bool {
            for _ in 0..<1_000 where changes == seen { try await Task.sleep(for: .milliseconds(10)) }
            return changes > seen
        }
        for _ in 0..<60 {
            NotificationCenter.default.post(name: ModelContext.didSave, object: nil)
            try await Task.sleep(for: .milliseconds(5))
        }
        try check(changes > 0, "a steady stream of saves must not hold off every refresh")
        let seen = changes
        NotificationCenter.default.post(name: ModelContext.didSave, object: nil)
        try check(try await waitForChange(after: seen), "the last save of a stream is always announced")

        let counter = HomeStreakCounter()
        for offset in 0..<40 {
            // The save lands while a count is running, at a different point each time.
            let running = Task { await counter.recount(request()) }
            try await Task.sleep(for: .microseconds(offset * 50))
            try addDay(offset)
            await counter.recount(request())
            await running.value
            try check(counter.counted?.count == offset + 1, "a save during a count is counted after it")
        }
        let daily = Task { await counter.recount(request()) }
        await Task.yield()
        await counter.recount(request(weekly: true))
        await daily.value
        try check(counter.counted?.request == request(weekly: true), "a slower daily count must not replace the weekly one")
        for run in try context.fetch(FetchDescriptor<RunningSession>()) { context.delete(run) }
        try context.save()
        await counter.recount(request())
        try check(counter.counted?.count == 0, "deleting every activity ends the streak")

        // iCloud imports write through their own coordinator on the same file.
        try addDay(0)
        try await Task.sleep(for: .milliseconds(200))
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: types) else {
            throw Failure.failed("the import fixture has a model")
        }
        let importer = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try importer.addPersistentStore(type: .sqlite, at: url, options: [
            NSPersistentHistoryTrackingKey: true, NSPersistentStoreRemoteChangeNotificationPostOptionKey: true])
        let imports = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        imports.persistentStoreCoordinator = importer
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        for (expected, change) in [(2, "import"), (1, "imported delete")] {
            let seen = changes
            try await imports.perform {
                if expected == 2 {
                    let run = NSEntityDescription.insertNewObject(forEntityName: "RunningSession", into: imports)
                    run.setValue(UUID(), forKey: "id")
                    run.setValue(yesterday, forKey: "date")
                } else {
                    let fetch = NSFetchRequest<NSManagedObject>(entityName: "RunningSession")
                    fetch.predicate = NSPredicate(format: "date == %@", yesterday as NSDate)
                    try imports.fetch(fetch).forEach(imports.delete)
                }
                try imports.save()
            }
            try check(try await waitForChange(after: seen), "an \(change) refreshes Home")
            await counter.recount(request())
            try check(counter.counted?.count == expected, "an \(change) reaches the streak")
        }
        return checks
    }

    /// The streak rule stated over complete newest-first arrays.
    @MainActor private static func liveStreak(runs: [RunningSession], workouts: [WorkoutSession], weekly: Bool,
                                              now: Date, calendar: Calendar) -> Int {
        let component: Calendar.Component = weekly ? .weekOfYear : .day
        var active = Set(runs.compactMap { calendar.dateInterval(of: component, for: $0.date)?.start })
        for workout in workouts where WorkoutStatistics.hasActivity(workout) {
            if let start = calendar.dateInterval(of: component, for: workout.date)?.start { active.insert(start) }
        }
        guard var period = calendar.dateInterval(of: component, for: now)?.start else { return 0 }
        var count = active.contains(period) ? 1 : 0
        while let previous = calendar.dateInterval(of: component, for: period.addingTimeInterval(-1))?.start,
              active.contains(previous) {
            count += 1
            period = previous
        }
        return count
    }

    nonisolated private static func paritySnapshot(sessions: [WorkoutSession]) -> ParitySnapshot {
        var fingerprints: [UUID: [String]] = [:]
        var strengthSets: [UUID: [StrengthKey: Int]] = [:]
        var allSets: [WorkoutStatistics.ConfirmedStrengthSet] = []
        for session in sessions {
            fingerprints[session.id] = WorkoutStatistics.backgroundMeasurementFingerprints(in: session)
            let sets = WorkoutStatistics.confirmedStrengthSets(in: session)
            strengthSets[session.id] = strengthProjection(sets)
            allSets.append(contentsOf: sets)
        }
        var oneRepMax: [String: [String: Double]] = [:]
        for unit in ["kg", "lbs"] {
            oneRepMax[unit] = WorkoutStatistics.estimatedOneRepMaxByExercise(from: allSets, targetUnit: unit)
        }
        return ParitySnapshot(fingerprints: fingerprints, strengthSets: strengthSets, oneRepMax: oneRepMax)
    }

    nonisolated private static func strengthProjection(_ sets: [WorkoutStatistics.ConfirmedStrengthSet]) -> [StrengthKey: Int] {
        var result: [StrengthKey: Int] = [:]
        for set in sets {
            result[StrengthKey(name: set.normalizedExerciseName, reps: set.reps,
                               weightBits: set.weight.bitPattern, unit: set.weightUnit), default: 0] += 1
        }
        return result
    }

    /// The strength sets the MainActor measurement implies: positive reps, finite positive weight, a name.
    private static func strengthProjection(_ fingerprints: [String], logs: [ExerciseLog]) -> [StrengthKey: Int] {
        let logsByID = Dictionary(logs.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [StrengthKey: Int] = [:]
        for print in fingerprints {
            let parts = print.split(separator: "|").map(String.init)
            guard parts.count == 4, parts[1] == "strength", let reps = Int(parts[2]),
                  let bits = UInt64(parts[3]), let log = logsByID[parts[0]] else { continue }
            let weight = Double(bitPattern: bits)
            guard reps > 0, weight.isFinite, weight > 0 else { continue }
            let name = WorkoutStatistics.normalizeExerciseName(log.exerciseDefinition?.name ?? log.exerciseName ?? "")
            guard !name.isEmpty else { continue }
            result[StrengthKey(name: name, reps: reps, weightBits: bits, unit: log.weightUnit), default: 0] += 1
        }
        return result
    }
}
#endif
