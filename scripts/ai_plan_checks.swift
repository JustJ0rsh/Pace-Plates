import CoreData
import Foundation
import SQLite3
import SwiftData

// Compares everything an AI plan reads with the reads it replaced, on random histories.
// The runner copies the app's functions into AppPlan.swift, so this always tests the shipped code.

/// The clock and calendar both versions see.
enum Moment {
    nonisolated(unsafe) static var now = Date()
    nonisolated(unsafe) static var calendar = Calendar(identifier: .gregorian)
}

/// Stands in for Apple Health, which both versions read the same way.
struct HealthKitManager {
    struct Workout { let endDate: Date, duration: TimeInterval, meters: Double }
    nonisolated(unsafe) static var shared = HealthKitManager()
    var available = false, steps = 0, workouts: [Workout] = []

    static func isHealthDataAvailable() -> Bool { shared.available }
    static func recordedDistanceMeters(for workout: Workout) -> Double { workout.meters }
    func todayStepCount() async throws -> Int { steps }
    func fetchRecentRuns(limit: Int) async throws -> [Workout] { Array(workouts.prefix(limit)) }
}

// MARK: - Before this change, frozen for comparison. Not used by the app.

enum MainPlan {
    @MainActor
    static func collectRecentStats(
        context: ModelContext,
        weightUnit: String,
        distanceUnit: String,
        mode: WorkoutPlanGenerator.Mode
    ) async -> WorkoutPlanGenerator.UserStats {
        // Last 14 days
        let calendar = Moment.calendar
        let start = calendar.date(byAdding: .day, value: -14, to: Moment.now) ?? Moment.now
        // This week (locale-aware)
        let startOfWeek: Date = {
            let comps = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: Moment.now)
            return calendar.date(from: comps) ?? calendar.startOfDay(for: Moment.now)
        }()

        // The compact chat prompt uses only experience, latest weight and recent running stats.
        var runQuery = FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        var weightQuery = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        if mode == .ask {
            runQuery.predicate = #Predicate<RunningSession> { $0.date >= start }
            weightQuery.fetchLimit = 1
        }
        let workouts = mode == .plan ? (try? context.fetch(FetchDescriptor<WorkoutSession>())) ?? [] : []
        let runs = (try? context.fetch(runQuery)) ?? []
        let exerciseDefs = mode == .plan ? (try? context.fetch(FetchDescriptor<ExerciseDefinition>())) ?? [] : []
        let weights = (try? context.fetch(weightQuery)) ?? []

        let recentWorkouts = workouts.filter { $0.date >= start }
        let recentRuns = mode == .plan ? runs.filter { $0.date >= start } : runs
        let weeklyRuns = mode == .plan ? runs.filter { $0.date >= startOfWeek } : []

        // Volume = sum(reps * weight) across logs
        var totalLifted: Double = 0
        var detailedWorkouts: [WorkoutPlanGenerator.DetailedWorkout] = []
        
        for session in recentWorkouts {
            let sessionLogs: [ExerciseLog] = session.exerciseLogs ?? []
            let logs = sessionLogs.filter {
                isCompletedPositiveStrengthSet($0)
            }
            var sessionVolume: Double = 0
            var exerciseNames: [String] = []
            
            for log in logs {
                let w = convertWeight(log.weight, from: log.weightUnit, to: weightUnit)
                let logVolume = Double(log.effectiveReps) * w
                sessionVolume += logVolume
                totalLifted += logVolume
                
                if let name = log.exerciseName, !exerciseNames.contains(name) {
                    exerciseNames.append(name)
                }
            }
            
            detailedWorkouts.append(WorkoutPlanGenerator.DetailedWorkout(
                date: session.date,
                exercises: exerciseNames,
                totalVolume: sessionVolume
            ))
        }

        // Distance in desired unit
        var totalDistance: Double = 0
        var weeklyDistance: Double = 0
        var detailedRuns: [WorkoutPlanGenerator.DetailedRun] = []
        // For distance-weighted average pace
        var aggDurationSec14d: TimeInterval = 0
        var aggDistanceUnits14d: Double = 0
        var recentDistances: [Double] = []
        
        for run in recentRuns {
            let baseMi = run.distanceUnit.lowercased().contains("mi")
            let value = run.distance
            let inKm = baseMi ? value * 1.60934 : value
            let targetKm = distanceUnit.lowercased().contains("km")
            let converted = targetKm ? inKm : inKm / 1.60934
            totalDistance += converted
            
            // Pace aggregation (distance-weighted): sum times, sum distances
            let distInUnit = targetKm ? inKm : inKm / 1.60934
            if distInUnit > 0, run.duration > 0 {
                aggDurationSec14d += run.duration
                aggDistanceUnits14d += distInUnit
            }
            if converted > 0 { recentDistances.append(converted) }

            if mode == .plan {
                detailedRuns.append(WorkoutPlanGenerator.DetailedRun(
                    date: run.date,
                    distance: run.distance,
                    duration: run.duration,
                    distanceUnit: run.distanceUnit
                ))
            }
        }

        // Weekly distance from local runs
        for run in weeklyRuns {
            let baseMi = run.distanceUnit.lowercased().contains("mi")
            let value = run.distance
            let inKm = baseMi ? value * 1.60934 : value
            let targetKm = distanceUnit.lowercased().contains("km")
            let converted = targetKm ? inKm : inKm / 1.60934
            weeklyDistance += converted
        }

        let latestWeight = weights.first?.weightUnit == weightUnit ? weights.first?.weight : (weights.first.map { convertWeight($0.weight, from: $0.weightUnit, to: weightUnit) })

        let baselines = mode == .plan
            ? baselines(context: context, preferredUnit: weightUnit)
            : []
        
        // Fetch HealthKit data asynchronously
        var todaySteps: Int? = nil
        var recentHealthKitRuns = 0
        var avgRecentPace: String? = nil
        
        if mode == .plan || aggDistanceUnits14d <= 0, HealthKitManager.isHealthDataAvailable() {
            let hkManager = HealthKitManager.shared
            if mode == .plan {
                todaySteps = try? await hkManager.todayStepCount()
            }
            if let hkWorkouts = try? await hkManager.fetchRecentRuns(limit: 10) {
                let recent = hkWorkouts.filter { $0.endDate >= start }
                recentHealthKitRuns = recent.count

                // If we don't have any local runs in the last 14d, fall back to HK for avg pace
                if aggDistanceUnits14d <= 0 {
                    var hkTotalDuration: TimeInterval = 0
                    var hkTotalDistanceUnits: Double = 0
                    for workout in recent {
                        let distanceM = HealthKitManager.recordedDistanceMeters(
                            for: workout
                        )
                        guard distanceM > 0 else { continue }
                        let duration = workout.duration
                        let distanceInUnit = distanceUnit.lowercased().contains("km") ? distanceM / 1000.0 : distanceM / 1609.34
                        hkTotalDuration += duration
                        hkTotalDistanceUnits += distanceInUnit
                    }
                    if hkTotalDistanceUnits > 0 {
                        let paceMinPerUnit = (hkTotalDuration / 60.0) / hkTotalDistanceUnits
                        let mins = Int(paceMinPerUnit)
                        let secs = Int((paceMinPerUnit - Double(mins)) * 60)
                        avgRecentPace = String(
                            format: "%d:%02d per %@",
                            mins, secs,
                            distanceUnit.lowercased().contains("km") ? "km" : "mi"
                        )
                    }
                }
            }
        }

        // If we have local data, compute distance-weighted average pace from it
        if aggDistanceUnits14d > 0 {
            let paceMinPerUnit = (aggDurationSec14d / 60.0) / aggDistanceUnits14d
            let mins = Int(paceMinPerUnit)
            let secs = Int((paceMinPerUnit - Double(mins)) * 60)
            avgRecentPace = String(
                format: "%d:%02d per %@",
                mins, secs,
                distanceUnit.lowercased().contains("km") ? "km" : "mi"
            )
        }
        
        // Compute typical distance (median of last up to 6 runs)
        var typicalRunDistance: Double? = nil
        var suggestedLongRun: Double? = nil
        if !recentDistances.isEmpty {
            // `runs` is newest-first, so prefix(6) is deterministically the six
            // most recent qualifying local runs.
            let sorted = recentDistances.prefix(6).sorted()
            if !sorted.isEmpty {
                let mid = sorted.count / 2
                let median = sorted.count % 2 == 0 ? (sorted[mid-1] + sorted[mid]) / 2.0 : sorted[mid]
                typicalRunDistance = roundRunDistance(median, unit: distanceUnit)
                if let base = typicalRunDistance {
                    // Increase long run by ~15% with a minimum floor of +0.5 (mi) or +1.0 (km)
                    let minStep = distanceUnit.lowercased().contains("km") ? 1.0 : 0.5
                    let inc = max(base * 0.15, minStep)
                    suggestedLongRun = roundRunDistance(base + inc, unit: distanceUnit)
                }
            }
        }

        // Get experience level from UserDefaults
        let experienceLevel = UserDefaults.standard.string(forKey: "experienceLevel") ?? "beginner"
        
        return WorkoutPlanGenerator.UserStats(
            workoutSessions: recentWorkouts.count,
            totalLifted: totalLifted,
            runSessions: recentRuns.count,
            totalDistance: totalDistance,
            weeklyRunSessions: weeklyRuns.count,
            weeklyDistance: weeklyDistance,
            typicalRunDistance: typicalRunDistance,
            suggestedLongRunDistance: suggestedLongRun,
            latestWeight: latestWeight,
            weightUnit: weightUnit,
            distanceUnit: distanceUnit,
            exerciseBaselines: baselines,
            exerciseLibrary: exerciseDefs.map { $0.name }.sorted(),
            todaySteps: todaySteps,
            recentHealthKitRuns: recentHealthKitRuns,
            avgRecentPace: avgRecentPace,
            detailedRuns: detailedRuns,
            detailedWorkouts: detailedWorkouts,
            experienceLevel: experienceLevel
        )
    }

    private static func roundRunDistance(_ value: Double, unit: String) -> Double {
        // Round to realistic increments: 0.5 for miles, 1.0 for km
        if unit.lowercased().contains("km") {
            return (value / 1.0).rounded() * 1.0
        } else {
            return (value / 0.5).rounded() * 0.5
        }
    }

    private static func convertWeight(_ value: Double, from: String, to: String) -> Double {
        if from == to { return value }
        if from == "kg" && to == "lbs" { return value * 2.20462 }
        if from == "lbs" && to == "kg" { return value / 2.20462 }
        return value
    }

    static func isCompletedPositiveStrengthSet(_ log: ExerciseLog) -> Bool {
        log.isCompleted
            && !log.isCardio
            && log.reps > 0
            && log.weight.isFinite
            && log.weight > 0
    }

    // Estimate 1RM via Epley formula and find last working sets per reps count
    static func baselines(context: ModelContext, preferredUnit: String) -> [ExerciseBaseline] {
        let logs = ((try? context.fetch(FetchDescriptor<ExerciseLog>())) ?? [])
            .filter(isCompletedPositiveStrengthSet)
        var grouped: [String: [ExerciseLog]] = [:]
        for log in logs {
            guard let rawName = log.exerciseDefinition?.name ?? log.exerciseName else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            grouped[name, default: []].append(log)
        }
        var result: [ExerciseBaseline] = []
        for (name, arr) in grouped {
            var bestE1RM: Double = 0
            var lastByReps: [Int: (date: Date, weight: Double)] = [:]

            for log in arr {
                let weight = convertWeight(log.weight, from: log.weightUnit, to: preferredUnit)
                guard weight.isFinite, weight > 0 else { continue }

                // e1RM is a per-limb strength estimate. `effectiveReps` doubles
                // unilateral work for volume accounting, which would inflate
                // the estimated max and recommended load.
                let reps = log.reps
                let e1rm = epley1RM(weight: weight, reps: reps)
                if e1rm > bestE1RM { bestE1RM = e1rm }

                // Track most recent per reps
                let date = (log.workoutSession?.date) ?? Date.distantPast
                if let existing = lastByReps[reps] {
                    if date > existing.date { lastByReps[reps] = (date, weight) }
                } else {
                    lastByReps[reps] = (date, weight)
                }
            }

            let mapped = Dictionary(uniqueKeysWithValues: lastByReps.map { ($0.key, $0.value.weight) })
            result.append(ExerciseBaseline(name: name, e1rm: bestE1RM, lastByReps: mapped, occurrences: arr.count))
        }
        // Sort by frequency then by e1RM descending, return top 10
        return result.sorted { lhs, rhs in
            if lhs.occurrences == rhs.occurrences { return lhs.e1rm > rhs.e1rm }
            return lhs.occurrences > rhs.occurrences
        }
    }

    private static func epley1RM(weight: Double, reps: Int) -> Double {
        if reps <= 1 { return weight }
        return weight * (1.0 + Double(reps) / 30.0)
    }
}

struct MainConversationText {
    let request: WorkoutPlanRequest

    func fillPlaceholdersIfNeeded(in full: String) -> String {
        // Replace lines like "- Day 1: ..." with simple, data-informed suggestions
        let baselines = MainPlan.baselines(context: request.modelContext, preferredUnit: request.weightUnit)
        guard !baselines.isEmpty else { return full }

        let unit = request.weightUnit
        let top = Array(baselines.prefix(5))
        var idx = 0

        func trio() -> String {
            // Pick three exercises, rotating
            let a = top[idx % top.count]; idx += 1
            let b = top[idx % top.count]; idx += 1
            let c = top[idx % top.count]; idx += 1
            let la = ExerciseRecommendationService.suggestedLoads(e1rm: a.e1rm, unit: unit, repTargets: [6])
            let lb = ExerciseRecommendationService.suggestedLoads(e1rm: b.e1rm, unit: unit, repTargets: [8])
            let lc = ExerciseRecommendationService.suggestedLoads(e1rm: c.e1rm, unit: unit, repTargets: [10])
            let sa = la[6].map { "**\(a.name)** — 4x6 @ \(Int($0)) \(unit)" } ?? "**\(a.name)** — 4x6"
            let sb = lb[8].map { "**\(b.name)** — 4x8 @ \(Int($0)) \(unit)" } ?? "**\(b.name)** — 4x8"
            let sc = lc[10].map { "**\(c.name)** — 3x10 @ \(Int($0)) \(unit)" } ?? "**\(c.name)** — 3x10"
            return "\(sa); \(sb); \(sc)"
        }

        let lines = full.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        let mapped = lines.map { line -> String in
            let t = line.trimmingCharacters(in: .whitespaces)
            // Match bullets starting with '-' or '•'
            if (t.hasPrefix("- Day ") || t.hasPrefix("• Day ")) && t.contains("...") {
                return line.replacingOccurrences(of: "...", with: trio())
            }
            return line
        }
        return mapped.joined(separator: "\n")
    }
}

/// The exercise picker's reader before it was shared.
enum MainPicker {
    static func storedSets(in container: ModelContainer) throws -> [WorkoutStatistics.ConfirmedStrengthSet]? {
        let histories = container.configurations.filter {
            ($0.schema ?? container.schema).entitiesByName["ExerciseLog"] != nil
        }
        guard histories.count == 1, let history = histories.first, !history.isStoredInMemoryOnly else { return nil }
        // SwiftData stamps every store in a container with the whole container's schema.
        let types = PersistenceController.legacyModelTypes
            + (container.schema.entitiesByName["CoachPlanRevision"] == nil ? [] : CoachPersistence.modelTypes)
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: types) else { return nil }
        do {
            return try autoreleasepool {
                let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
                let store = try coordinator.addPersistentStore(
                    ofType: NSSQLiteStoreType, configurationName: nil, at: history.url,
                    options: [NSReadOnlyPersistentStoreOption: true, NSPersistentHistoryTrackingKey: true])
                defer { try? coordinator.remove(store) }
                let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
                context.persistentStoreCoordinator = coordinator
                return try context.performAndWait {
                    let request = NSFetchRequest<NSDictionary>(entityName: "ExerciseLog")
                    request.resultType = .dictionaryResultType
                    request.propertiesToFetch = StoredSet.columns
                    request.returnsDistinctResults = true
                    request.predicate = NSPredicate(format: "workoutSession != nil")
                    return try context.fetch(request).compactMap {
                        try Task.checkCancellation()
                        let row = StoredSet($0)
                        guard WorkoutStatistics.countsStatus(row.executionStatusRaw) else { return nil }
                        return WorkoutStatistics.confirmedStrengthSet(
                            row, planned: WorkoutStatistics.isPlanned(row), definitionName: row.definitionName)
                    }
                }
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    private struct StoredSet: LoggedSet, LoggedSession {
        // Keys are built once: a Swift string would be bridged again for every value read.
        static let columns: [NSString] = [
            "exerciseName", "exerciseType", "isCompleted", "reps", "weight", "weightUnit", "loadBasis",
            "durationSeconds", "distance", "distanceUnit", "actualReps", "actualWeight", "actualDurationSeconds",
            "exerciseDefinition.name", "workoutSession.executionStatusRaw", "workoutSession.sourceTemplateID",
            "workoutSession.coachExecutionID", "workoutSession.plannedSessionID", "workoutSession.completionProvenance"
        ]

        let exerciseName: String?
        let isCardio: Bool
        let isCompleted: Bool
        let reps: Int
        let weight: Double
        let weightUnit: String
        let loadBasis: String?
        let durationSeconds: Int?
        let distance: Double?
        let distanceUnit: String?
        let actualReps: Int?
        let actualWeight: Double?
        let actualDurationSeconds: Double?
        let definitionName: String?
        let executionStatusRaw: String
        let sourceTemplateID: UUID?
        let coachExecutionID: UUID?
        let plannedSessionID: UUID?
        let completionProvenance: String?

        /// Reads the values in the order of `columns`.
        init(_ row: NSDictionary) {
            var next = Self.columns.makeIterator()
            func value() -> Any? { next.next().flatMap { row.object(forKey: $0) } }
            func number() -> NSNumber? { value() as? NSNumber }
            exerciseName = value() as? String
            isCardio = value() as? String == "cardio"
            isCompleted = number()?.boolValue ?? false
            reps = number()?.intValue ?? 0
            weight = number()?.doubleValue ?? 0
            weightUnit = value() as? String ?? ""
            loadBasis = value() as? String
            durationSeconds = number()?.intValue
            distance = number()?.doubleValue
            distanceUnit = value() as? String
            actualReps = number()?.intValue
            actualWeight = number()?.doubleValue
            actualDurationSeconds = number()?.doubleValue
            definitionName = value() as? String
            executionStatusRaw = value() as? String ?? ""
            sourceTemplateID = value() as? UUID
            coachExecutionID = value() as? UUID
            plannedSessionID = value() as? UUID
            completionProvenance = value() as? String
        }
    }
}

// MARK: - Comparison

/// Every fetch Core Data runs, with its limits. SwiftData's own fetches pass through here too.
enum Fetches {
    nonisolated(unsafe) static var seen: [String] = []

    static func watch() {
        typealias Fetch = @convention(c) (NSManagedObjectContext, Selector, NSFetchRequest<NSFetchRequestResult>, UnsafeMutableRawPointer?) -> Unmanaged<NSArray>?
        let name = NSSelectorFromString("executeFetchRequest:error:"), method = class_getInstanceMethod(NSManagedObjectContext.self, name)!
        let original = unsafeBitCast(method_getImplementation(method), to: Fetch.self)
        let recorded: @convention(block) (NSManagedObjectContext, NSFetchRequest<NSFetchRequestResult>, UnsafeMutableRawPointer?) -> Unmanaged<NSArray>? = {
            seen.append("\($1.entityName ?? $1.entity?.name ?? "?")\($1.resultType == .dictionaryResultType ? " columns" : "")"
                        + "\($1.predicate == nil ? "" : " some")\($1.fetchLimit == 0 ? "" : " limit \($1.fetchLimit)")")
            return original($0, name, $1, $2)
        }
        method_setImplementation(method, imp_implementationWithBlock(recorded))
    }
}

struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &self) == 0 }
    mutating func pick<T>(_ values: [T]) -> T { values.randomElement(using: &self)! }
}

struct Failed: Error, CustomStringConvertible { let description: String }

@MainActor final class Checks {
    var count = 0
    func check(_ passed: Bool, _ message: @autoclosure () -> String) throws {
        guard passed else { throw Failed(description: "FAILED: \(message())") }
        count += 1
    }
}

func text(_ value: Double?) -> String { value.map { "\($0)/\(String($0.bitPattern, radix: 16))" } ?? "nil" }

/// In order. The runner fixes Swift's hashing, so ties land in the same order in both versions.
func text(_ baselines: [ExerciseBaseline]) -> String {
    baselines.map { baseline in
        "\(baseline.name.debugDescription) x\(baseline.occurrences) e1rm \(text(baseline.e1rm)) "
            + baseline.lastByReps.sorted { $0.key < $1.key }.map { "\($0.key):\(text($0.value))" }.joined(separator: " ")
    }.joined(separator: "\n")
}

func text(_ s: WorkoutPlanGenerator.UserStats) -> String {
    """
    workouts \(s.workoutSessions) lifted \(text(s.totalLifted)) runs \(s.runSessions) \(text(s.totalDistance)) \
    week \(s.weeklyRunSessions) \(text(s.weeklyDistance)) typical \(text(s.typicalRunDistance)) long \(text(s.suggestedLongRunDistance))
    weight \(text(s.latestWeight)) \(s.weightUnit) \(s.distanceUnit) steps \(s.todaySteps ?? -1) health \(s.recentHealthKitRuns) \
    pace \(s.avgRecentPace ?? "nil") level \(s.experienceLevel)
    library \(s.exerciseLibrary)
    \(s.detailedRuns.map { "run \(text($0.date.timeIntervalSinceReferenceDate)) \(text($0.distance)) \(text($0.duration)) \($0.distanceUnit)" }.joined(separator: "\n"))
    \(s.detailedWorkouts.map { "workout \(text($0.date.timeIntervalSinceReferenceDate)) \($0.exercises) \(text($0.totalVolume))" }.joined(separator: "\n"))
    \(text(s.exerciseBaselines))
    """
}

/// Every answer an AI request takes from the history, as text.
@MainActor func answers(shipped: Bool, _ context: ModelContext, weightUnit: String, distanceUnit: String) async -> [String] {
    var result: [String] = []
    for mode in [WorkoutPlanGenerator.Mode.plan, .ask] {
        let stats = shipped
            ? await WorkoutPlanGenerator.collectRecentStats(context: context, weightUnit: weightUnit, distanceUnit: distanceUnit, mode: mode)
            : await MainPlan.collectRecentStats(context: context, weightUnit: weightUnit, distanceUnit: distanceUnit, mode: mode)
        result.append("\(mode) summary\n" + text(stats))
        result.append("\(mode) prompt\n" + (mode == .plan
            ? AIPromptBuilder.buildPlanPrompt(goal: "gain", context: "No barbell", weightUnit: weightUnit, distanceUnit: distanceUnit, userStats: stats)
            : AIPromptBuilder.buildConversationPrompt(goal: "gain", question: "How far?", weightUnit: weightUnit, distanceUnit: distanceUnit, userStats: stats)))
    }
    result.append("baselines\n" + text(shipped ? ExerciseRecommendationService.baselines(context: context, preferredUnit: weightUnit)
                                               : MainPlan.baselines(context: context, preferredUnit: weightUnit)))
    let request = WorkoutPlanRequest(goal: "gain", extraContext: "", weightUnit: weightUnit, distanceUnit: distanceUnit, modelContext: context)
    let app = AppConversationText(mode: .plan, request: request, cachedBaselinePaceMinPerUnit: nil), main = MainConversationText(request: request)
    for reply in replies {
        let clean = app.sanitize(reply)
        result.append("filled\n" + (shipped ? app.fillPlaceholdersIfNeeded(in: clean) : main.fillPlaceholdersIfNeeded(in: clean)))
    }
    return result
}

let replies = [
    "## This Week's Training Plan\n- Day 1: ...\n• Day 2: Upper ... then ...\n  - Day 3: ...\nDay 4: ...\n- Day 5: Rest",
    "## This Week's Training Plan\r\n- Day 1: Squat\r\n\r- Day 2: 5x5 @ 100\nWait for it...",
    "Training plan\n- Day 1: ...", ""
]

// MARK: - Random histories

enum Kind: CaseIterable { case twoStores, oneStore, memory }

@MainActor func makeStore(_ kind: Kind, at url: URL) throws -> ModelContainer {
    let legacy = Schema(PersistenceController.legacyModelTypes), all = Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
    switch kind {
    case .memory:
        return try ModelContainer(for: all, configurations: ModelConfiguration(schema: all, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    case .oneStore:
        return try ModelContainer(for: legacy, configurations: ModelConfiguration(schema: legacy, url: url, cloudKitDatabase: .none))
    case .twoStores: // As in the app: history in one store, Coach records in another.
        return try ModelContainer(for: all, configurations:
            ModelConfiguration(schema: legacy, url: url, cloudKitDatabase: .none),
            ModelConfiguration(CoachPersistence.configurationName, schema: Schema(CoachPersistence.modelTypes),
                               url: url.appendingPathExtension("coach"), cloudKitDatabase: .none))
    }
}

func manual(_ container: ModelContainer) -> ModelContext {
    let context = ModelContext(container)
    context.autosaveEnabled = false
    return context
}

@MainActor struct History {
    var random: Random
    let start: Date, week: Date
    var clock: [Date] = []
    let names: [String?] = ["Squat", "squat", " Bench Press ", "Bench Press", "Row", "Curl", "Přítah", "Assisted Pull-Up", "", "  ", nil]
    let units = ["lbs", "kg", "LBS", "lb", "kilograms", "stone", ""]

    init(random: Random) {
        self.random = random
        start = Moment.calendar.date(byAdding: .day, value: -14, to: Moment.now)!
        week = Moment.calendar.date(from: Moment.calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: Moment.now))!
    }

    /// Often a date already used or right on the edge of a window, so ties and boundaries are common.
    mutating func date() -> Date {
        if !clock.isEmpty, random.chance(3) { return random.pick(clock) }
        func beside(_ edge: Date, _ random: inout Random) -> Date {
            let time = edge.timeIntervalSinceReferenceDate
            return Date(timeIntervalSinceReferenceDate: random.pick([time, time.nextUp, time.nextDown, time - 1, time + 1]))
        }
        let date: Date
        switch Int.random(in: 0..<12, using: &random) {
        case 0, 1: date = beside(start, &random)
        case 2, 3: date = beside(week, &random)
        case 4: date = beside(Moment.now, &random)
        case 5: date = Moment.now.addingTimeInterval(Double.random(in: 0...40 * 86400, using: &random))
        case 6: date = random.pick([.distantPast, .distantFuture, Date(timeIntervalSince1970: 0)])
        case 7, 8: date = Moment.now.addingTimeInterval(-Double.random(in: 0...900 * 86400, using: &random))
        default: date = Moment.now.addingTimeInterval(-Double.random(in: 0...20 * 86400, using: &random))
        }
        clock.append(date)
        return date
    }

    mutating func set(_ sessions: [WorkoutSession], _ exercises: [ExerciseDefinition], _ context: ModelContext) {
        let log = ExerciseLog(reps: random.pick([0, 1, 3, 5, 5, 8, 8, 10, 12, 20, -4]), weight: weight(), weightUnit: random.pick(units),
                              setNumber: 1, exerciseName: random.pick(names),
                              exerciseType: random.pick(["strength", "strength", "strength", "strength", nil, "cardio", "Cardio", "CARDIO", " cardio", "", "other"]),
                              isCompleted: !random.chance(6))
        log.isIsolated = random.chance(4)
        log.loadBasis = random.pick([nil, nil, nil, "external", "assistance", " Assistance "])
        if random.chance(6) { log.id = sharedID }
        context.insert(log)
        if !random.chance(4), !exercises.isEmpty { log.exerciseDefinition = random.pick(exercises) }
        if !random.chance(8), !sessions.isEmpty { log.workoutSession = random.pick(sessions) }
        guard random.chance(4) else { return }
        let same = ExerciseLog(reps: log.reps, weight: log.weight, weightUnit: log.weightUnit, setNumber: 2, exerciseName: log.exerciseName,
                               exerciseType: log.exerciseType, isCompleted: log.isCompleted)
        context.insert(same)
        same.loadBasis = log.loadBasis
        same.exerciseDefinition = log.exerciseDefinition
        same.workoutSession = log.workoutSession
    }
    let sharedID = UUID()

    mutating func weight() -> Double {
        random.pick([0, -0.0, -20, 2.5, 100, 100, 102.5, 61.23, 225, .nan, .infinity, -.infinity, 1e15, .leastNonzeroMagnitude,
                     Double.random(in: 1...300, using: &random)])
    }

    mutating func exercise(_ context: ModelContext) -> ExerciseDefinition {
        let exercise = ExerciseDefinition(name: random.pick(names) ?? "Dip", muscleGroup: "Legs", isUserDefined: random.chance(2))
        if random.chance(4) { exercise.id = sharedID }
        context.insert(exercise)
        return exercise
    }
    mutating func workout(_ context: ModelContext) -> WorkoutSession {
        let workout = WorkoutSession(date: date(), title: "W", executionStatus: random.pick([.completed, .inProgress]))
        if random.chance(3) { workout.executionStatusRaw = random.pick(["legacy_recorded", "planned", "cancelled"]) }
        if random.chance(6) { workout.id = sharedID }
        context.insert(workout)
        return workout
    }
    mutating func run(_ context: ModelContext) {
        let run = RunningSession(date: date(), distance: random.pick([0, 5, 5.2, 10, -3, .nan, .infinity, Double.random(in: 0.1...30, using: &random)]),
                                 distanceUnit: random.pick(["km", "mi", "miles", "KM", "m", ""]),
                                 duration: random.pick([0, 1500, 1800, 3600, -10, Double.random(in: 60...9000, using: &random)]),
                                 locations: random.chance(3) ? Data(repeating: 7, count: 300_000) : nil,
                                 activityType: random.pick(["running", "walking"]))
        if random.chance(6) { run.id = sharedID }
        context.insert(run)
    }
    mutating func bodyWeight(_ context: ModelContext) {
        let entry = WeightEntry(date: date(), weight: random.pick([180, 181.5, 0, -1, .nan, .infinity, Double.random(in: 50...300, using: &random)]),
                                weightUnit: random.pick(units))
        if random.chance(6) { entry.id = sharedID }
        context.insert(entry)
    }

    /// A small history. SwiftData stores the records of one save in a different order every run, so each
    /// record gets its own save. Then the same seed always gives the same store.
    mutating func fill(_ context: ModelContext, empty: Bool) throws {
        func many(_ most: Int, _ random: inout Random) -> Int { empty ? 0 : Int.random(in: 0...most, using: &random) }
        var exercises: [ExerciseDefinition] = [], workouts: [WorkoutSession] = []
        for _ in 0..<many(6, &random) { exercises.append(exercise(context)); try context.save() }
        for _ in 0..<many(12, &random) { workouts.append(workout(context)); try context.save() }
        for _ in 0..<many(70, &random) { set(workouts, exercises, context); try context.save() }
        for _ in 0..<many(14, &random) { run(context); try context.save() }
        for _ in 0..<many(10, &random) { bodyWeight(context); try context.save() }
    }

    /// Changes left unsaved in the context both versions read.
    mutating func change(_ context: ModelContext, insert: Bool, edit: Bool, delete: Bool) throws {
        var exercises = try context.fetch(FetchDescriptor<ExerciseDefinition>()), workouts = try context.fetch(FetchDescriptor<WorkoutSession>())
        let sets = try context.fetch(FetchDescriptor<ExerciseLog>())
        let runs = try context.fetch(FetchDescriptor<RunningSession>()), weights = try context.fetch(FetchDescriptor<WeightEntry>())
        if delete {
            for item in sets where random.chance(5) { context.delete(item) }
            for item in runs where random.chance(3) { context.delete(item) }
            for item in weights where random.chance(2) { context.delete(item) }
            for item in workouts where random.chance(5) { context.delete(item); workouts.removeAll { $0 === item } }
            for item in exercises where random.chance(5) { context.delete(item); exercises.removeAll { $0 === item } }
        }
        if edit {
            for item in exercises where random.chance(3) { item.name = random.pick(names) ?? "Renamed" }
            for item in workouts where random.chance(3) { item.date = date() }
            for item in runs where !item.isDeleted && random.chance(3) { item.date = date(); item.distance = 7 }
            for item in weights where !item.isDeleted && random.chance(2) { item.date = date(); item.weight = 199 }
            for item in sets where !item.isDeleted && random.chance(4) {
                item.weight = weight()
                item.isCompleted.toggle()
                if random.chance(2) { item.workoutSession = workouts.randomElement(using: &random) }
                if random.chance(2) { item.exerciseDefinition = exercises.randomElement(using: &random) }
            }
        }
        if insert {
            workouts.append(workout(context))
            exercises.append(exercise(context))
            for _ in 0..<8 { set(workouts, exercises, context) }
            for _ in 0..<3 { run(context); bodyWeight(context) }
        }
    }
}

/// Days when a two-week window or the week behaves unusually, in the calendars people use.
@MainActor func setMoment(_ index: Int) -> String {
    let zone = ["America/New_York", "Europe/Berlin", "Asia/Tokyo", "Australia/Lord_Howe", "Pacific/Apia", "Africa/Cairo", "UTC"][index % 7]
    let day = ["2026-03-08T12:00:00Z", "2026-03-20T06:30:00Z", "2026-11-01T05:30:00Z", "2026-11-14T23:59:59Z", "2026-03-29T01:00:00Z",
               "2026-06-01T09:00:00Z", "2026-05-31T09:00:00Z", "2026-06-02T09:00:00Z", "2027-01-01T00:00:00Z", "2026-12-31T23:30:00Z",
               "2028-02-29T15:00:00Z"][index % 11]
    var calendar = Calendar(identifier: index % 13 == 0 ? .buddhist : index % 17 == 0 ? .islamicUmmAlQura : .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.firstWeekday = index % 2 + 1
    calendar.minimumDaysInFirstWeek = index % 3 == 0 ? 4 : 1
    Moment.calendar = calendar
    Moment.now = ISO8601DateFormatter().date(from: day)!.addingTimeInterval(Double(index % 5) * 0.123456789)
    return "\(day) \(zone) week starts \(calendar.firstWeekday)"
}

/// Runs SQL on the store file from outside SwiftData, for values the app cannot write itself.
@discardableResult func sql(_ url: URL, _ statement: String) throws -> OpaquePointer? {
    var database: OpaquePointer?
    guard sqlite3_open(url.path, &database) == SQLITE_OK, sqlite3_busy_timeout(database, 10_000) == SQLITE_OK,
          sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK else {
        throw Failed(description: "SQL failed: \(statement) \(String(cString: sqlite3_errmsg(database)))")
    }
    return database
}

@main struct Main {
    @MainActor static func main() async {
        let checks = Checks(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("ai-plan-\(UUID())")
        do {
            // The histories need more than the 256 open files iOS allows a process at first.
            var files = rlimit()
            getrlimit(RLIMIT_NOFILE, &files)
            files.rlim_cur = min(files.rlim_max, 8192)
            try checks.check(setrlimit(RLIMIT_NOFILE, &files) == 0 && files.rlim_cur >= 2048, "enough open files: \(files.rlim_cur)")
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Fetches.watch()
            // The runner starts several copies at once. Each takes its share of the histories; the last takes everything else.
            let part = Int(CommandLine.arguments[1])!, parts = Int(CommandLine.arguments[2])!
            if part < parts {
                try await randomHistories(checks, folder, part: part, of: parts)
            } else {
                try await missingValues(checks, folder)
                try await blockedStores(checks, folder)
                try await cancelled(checks, folder)
                try await loadsOnlyWhatItUses(checks, folder)
            }
            print("AI plan: \(checks.count) checks passed")
        } catch { print(error); exit(1) }
    }

    @MainActor static func same(_ checks: Checks, _ a: ModelContext, _ b: ModelContext, _ random: inout Random, _ label: String) async throws {
        let weightUnit = random.pick(["lbs", "kg"]), distanceUnit = random.pick(["mi", "km"])
        let shippedFirst = random.chance(2)
        var shipped = shippedFirst ? await answers(shipped: true, a, weightUnit: weightUnit, distanceUnit: distanceUnit) : []
        let main = await answers(shipped: false, b, weightUnit: weightUnit, distanceUnit: distanceUnit)
        if !shippedFirst { shipped = await answers(shipped: true, a, weightUnit: weightUnit, distanceUnit: distanceUnit) }
        for (new, old) in zip(shipped, main) {
            try checks.check(new == old, "\(label)\n--- main\n\(old)\n--- this change\n\(new)")
        }
    }

    @MainActor static func randomHistories(_ checks: Checks, _ folder: URL, part: Int, of parts: Int) async throws {
        var fast = 0, onDisk = 0
        for index in stride(from: part, to: 240, by: parts) {
            let label = "history \(index) at \(setMoment(index))"
            var history = History(random: Random(state: UInt64(index)))
            HealthKitManager.shared = HealthKitManager(available: index % 3 != 0, steps: index % 2 * 4000, workouts: (0..<index % 4).map {
                .init(endDate: history.start.addingTimeInterval(Double($0 - 1) * 86400), duration: 1800, meters: Double($0) * 2500)
            })
            let kind = index % 10 == 9 ? Kind.memory : index % 4 == 3 ? .oneStore : .twoStores
            let store = try makeStore(kind, at: folder.appendingPathComponent("\(index).store"))
            if kind != .memory { onDisk += 1 }
            let writer = manual(store)
            try history.fill(writer, empty: index % 24 == 5)
            try await same(checks, manual(store), manual(store), &history.random, label + ", saved")
            try await same(checks, writer, writer, &history.random, label + ", saved from the same context")
            if try ExerciseCatalogStrength.storedLogs(in: store, columns: ["reps"], distinct: false, matching: NSPredicate(value: true), { $0 }) != nil { fast += 1 }

            let picker = try ExerciseCatalogStrength.storedSets(in: store).map { $0.map { "\($0)" } }
            try checks.check(try picker == MainPicker.storedSets(in: store).map { $0.map { "\($0)" } } && (picker == nil) == (kind == .memory),
                             label + ", the picker's sets, in order")

            // A context that has already loaded everything, while another one changes and saves it.
            let warm = manual(store)
            _ = await answers(shipped: false, warm, weightUnit: "lbs", distanceUnit: "km")
            try history.change(writer, insert: true, edit: true, delete: index % 2 == 0)
            try writer.save()
            try await same(checks, warm, warm, &history.random, label + ", saved by another context")

            let edited = manual(store), step = index % 7 + 1
            try history.change(edited, insert: step & 1 != 0, edit: step & 2 != 0, delete: step & 4 != 0)
            // Until SwiftData has worked through the deletes, main's own first and second reads differ.
            edited.processPendingChanges()
            try await same(checks, edited, edited, &history.random, label + ", unsaved changes \(step)")
        }
        try checks.check(fast == onDisk && fast > 0, "\(fast) of \(onDisk) stores on disk use the quick read")
    }
    /// One small history on disk, closed again.
    @MainActor static func savedStore(_ url: URL, seed: UInt64) throws -> History {
        _ = setMoment(Int(seed))
        HealthKitManager.shared = HealthKitManager()
        var history = History(random: Random(state: seed))
        try autoreleasepool {
            let context = manual(try makeStore(.oneStore, at: url))
            for _ in 0..<4 { try history.fill(context, empty: false) }
        }
        return history
    }

    /// Values the app never writes itself, but a synced or damaged row can hold. A missing exercise name or
    /// workout title is left out: SwiftData stops the app when main reads one.
    @MainActor static func missingValues(_ checks: Checks, _ folder: URL) async throws {
        let columns = ["ZEXERCISELOG.ZEXERCISENAME", "ZEXERCISELOG.ZEXERCISETYPE", "ZEXERCISELOG.ZWEIGHTUNIT", "ZEXERCISELOG.ZWEIGHT", "ZEXERCISELOG.ZREPS",
                       "ZEXERCISELOG.ZISCOMPLETED", "ZWORKOUTSESSION.ZDATE", "ZRUNNINGSESSION.ZDISTANCEUNIT", "ZWEIGHTENTRY.ZWEIGHTUNIT"]
        for (index, column) in columns.enumerated() {
            let url = folder.appendingPathComponent("missing-\(index).store"), parts = column.split(separator: ".")
            var history = try savedStore(url, seed: UInt64(1000 + index))
            // Every third row, and always the ones that matter most: the newest weight and sets that count.
            let also = ["ZWEIGHTENTRY.ZWEIGHTUNIT": " OR ZDATE = (SELECT MAX(ZDATE) FROM ZWEIGHTENTRY)",
                        "ZEXERCISELOG.ZWEIGHTUNIT": " OR (ZISCOMPLETED = 1 AND ZREPS > 0 AND ZWEIGHT > 1 AND Z_PK % 2 = 0)"][column] ?? ""
            sqlite3_close(try sql(url, "UPDATE \(parts[0]) SET \(parts[1]) = NULL WHERE Z_PK % 3 = 0\(also)"))
            let store = try makeStore(.oneStore, at: url)
            for unit in ["lbs", "kg"] {
                try checks.check(text(ExerciseRecommendationService.baselines(context: manual(store), preferredUnit: unit))
                                 == text(MainPlan.baselines(context: manual(store), preferredUnit: unit)), "baselines in \(unit), \(column) missing")
            }
            // Main also stops when a workout from the last two weeks holds a set without a unit.
            guard column != "ZEXERCISELOG.ZWEIGHTUNIT" else { continue }
            try await same(checks, manual(store), manual(store), &history.random, "\(column) missing")
        }
        // A weight this large stops main while it writes the prompt, so compare the baselines alone.
        let store = try makeStore(.oneStore, at: folder.appendingPathComponent("large.store")), context = manual(store)
        for (reps, weight) in [(1, 1e300), (5, 1.7e308), (12, .greatestFiniteMagnitude), (8, 100)] {
            for unit in ["lbs", "kg"] { context.insert(ExerciseLog(reps: reps, weight: weight, weightUnit: unit, exerciseName: "Squat", isCompleted: true)) }
        }
        try context.save()
        for unit in ["lbs", "kg"] {
            try checks.check(text(ExerciseRecommendationService.baselines(context: manual(store), preferredUnit: unit))
                             == text(MainPlan.baselines(context: manual(store), preferredUnit: unit)), "very large weights in \(unit)")
        }
    }

    nonisolated static func rows(_ store: ModelContainer) throws -> [NSDictionary]? {
        try ExerciseCatalogStrength.storedLogs(in: store, columns: ["reps"], distinct: false, matching: NSPredicate(value: true)) { $0 }
    }

    @MainActor static func blockedStores(_ checks: Checks, _ folder: URL) async throws {
        // Another connection is halfway through a write: read what was saved before it, without waiting.
        let busy = folder.appendingPathComponent("busy.store")
        var history = try savedStore(busy, seed: 2001)
        let store = try makeStore(.oneStore, at: busy)
        let before = text(ExerciseRecommendationService.baselines(context: manual(store), preferredUnit: "lbs"))
        let writer = try sql(busy, "BEGIN EXCLUSIVE; UPDATE ZEXERCISELOG SET ZWEIGHT = 321, ZISCOMPLETED = 1, ZREPS = 5")
        let began = Date()
        try checks.check(try rows(store)?.isEmpty == false, "the quick read works during a write")
        try checks.check(text(ExerciseRecommendationService.baselines(context: manual(store), preferredUnit: "lbs")) == before,
                         "an unfinished write is not read")
        try await same(checks, manual(store), manual(store), &history.random, "during another write")
        try checks.check(Date().timeIntervalSince(began) < 10, "a write in progress does not hold the reads up")
        sqlite3_exec(writer, "COMMIT", nil, nil, nil)
        sqlite3_close(writer)
        try checks.check(text(ExerciseRecommendationService.baselines(context: manual(store), preferredUnit: "lbs")).contains("5:321"),
                         "a finished write is read")
        try await same(checks, manual(store), manual(store), &history.random, "after another write")

        // A protected file cannot be opened again while the app's own connection still works.
        let locked = folder.appendingPathComponent("locked.store")
        history = try savedStore(locked, seed: 2002)
        let open = try makeStore(.oneStore, at: locked)
        _ = await answers(shipped: false, manual(open), weightUnit: "lbs", distanceUnit: "km")
        try checks.check(try rows(open) != nil, "the store opens before it is locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        try checks.check(try rows(open) == nil, "a locked store cannot be read the quick way")
        try await same(checks, manual(open), manual(open), &history.random, "locked store")
        try checks.check(!ExerciseRecommendationService.baselines(context: manual(open), preferredUnit: "lbs").isEmpty, "a locked store still has baselines")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
        try await same(checks, manual(open), manual(open), &history.random, "unlocked store")
    }

    /// Closing the sheet cancels its task. Main ignored that while reading, and the picker stops.
    @MainActor static func cancelled(_ checks: Checks, _ folder: URL) async throws {
        let url = folder.appendingPathComponent("cancelled.store")
        let history = try savedStore(url, seed: 3001), store = try makeStore(.twoStores, at: url)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            var random = history.random
            try checks.check(Task.isCancelled && rows(store) != nil, "the quick read finishes in a cancelled task")
            try await same(checks, manual(store), manual(store), &random, "cancelled")
            Fetches.seen = []
            _ = ExerciseRecommendationService.baselines(context: manual(store), preferredUnit: "lbs")
            try checks.check(Fetches.seen == ["ExerciseLog columns some"], "a cancelled plan does not start over with the slow read: \(Fetches.seen)")
            for (name, read) in [("shared", { try ExerciseCatalogStrength.storedSets(in: store) }), ("main", { try MainPicker.storedSets(in: store) })] {
                var stopped = false
                do { _ = try read() } catch is CancellationError { stopped = true }
                try checks.check(stopped, "a cancelled picker stops its \(name) read")
            }
        }
        try await task.value
        var seen = 0, stopped = false
        do {
            _ = try ExerciseCatalogStrength.storedLogs(in: store, columns: ["reps"], distinct: false, matching: NSPredicate(value: true)) { row in
                seen += 1
                if seen == 3 { throw CancellationError() }
                return row
            }
        } catch is CancellationError { stopped = true }
        try checks.check(stopped && seen == 3, "a read cancelled partway stops at that row")
        // Each quick read opens the store again, so it has to close it again too, also when it is stopped.
        func openFiles() -> Int { (0..<Int32(8192)).filter { fcntl($0, F_GETFD) != -1 }.count }
        func readOften() throws {
            for _ in 0..<40 {
                _ = try rows(store)
                _ = try? ExerciseCatalogStrength.storedLogs(in: store, columns: ["reps"], distinct: false, matching: NSPredicate(value: true)) { _ -> Int? in
                    throw CancellationError()
                }
            }
        }
        // On iOS a closed file can take a moment to go, so settle first and allow a few.
        try readOften()
        let before = openFiles()
        try readOften()
        try checks.check(openFiles() < before + 8, "80 more quick reads leave no files open: \(before) before, \(openFiles()) after")
    }

    /// The point of the change: older records stay in the store.
    @MainActor static func loadsOnlyWhatItUses(_ checks: Checks, _ folder: URL) async throws {
        for (kind, sets) in [(Kind.twoStores, "ExerciseLog columns some"), (.memory, "ExerciseLog")] {
            _ = setMoment(6)
            let store = try makeStore(kind, at: folder.appendingPathComponent("reads-\(kind).store")), context = manual(store)
            context.insert(WeightEntry(date: Moment.now, weight: 181))
            context.insert(ExerciseLog(reps: 5, weight: 100, exerciseName: "Squat", isCompleted: true))
            try context.save()
            Fetches.seen = []
            let request = WorkoutPlanRequest(goal: "gain", extraContext: "", weightUnit: "lbs", distanceUnit: "km", modelContext: context)
            let reply = AppConversationText(mode: .plan, request: request, cachedBaselinePaceMinPerUnit: nil)
            _ = reply.fillPlaceholdersIfNeeded(in: "- Day 1: Squat 5x5")
            try checks.check(Fetches.seen.isEmpty, "\(kind): text with nothing to fill in reads nothing: \(Fetches.seen)")
            _ = await WorkoutPlanGenerator.collectRecentStats(context: context, weightUnit: "lbs", distanceUnit: "km", mode: .plan)
            try checks.check(Set(Fetches.seen) == ["WorkoutSession some", "RunningSession some", "ExerciseDefinition", "WeightEntry limit 1", sets],
                             "\(kind): a plan reads only what it uses: \(Fetches.seen)")
            Fetches.seen = []
            _ = await MainPlan.collectRecentStats(context: context, weightUnit: "lbs", distanceUnit: "km", mode: .plan)
            try checks.check(Set(Fetches.seen) == ["WorkoutSession", "RunningSession", "ExerciseDefinition", "WeightEntry", "ExerciseLog"],
                             "\(kind): main read everything: \(Fetches.seen)")
        }
    }
}
