import Foundation
import SwiftData
import GameKit

@MainActor
enum StreakService {
    // Daily streak thresholds: 7, 14, 30, 60, 90, 120, ... up to 365
    nonisolated static let dailyThresholds: [Int] = [7, 14, 30, 60, 90, 120, 150, 180, 210, 240, 270, 300, 330, 365]
    // Weekly streak thresholds up to 54 weeks
    nonisolated static let weeklyThresholds: [Int] = [4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48, 52, 54]

    static func refreshAndReport(using context: ModelContext) {
        // Streaks are read only to report them. Opting in later loses nothing,
        // because the next finish counts them again from saved history.
        guard GameCenterService.shared.isCommunityAccessEnabled else { return }
        let counts = streaks(using: context)
        reportAchievements(dailyStreak: counts.daily, weeklyStreak: counts.weekly)
    }

    /// Home shows a live streak only. Walk back from now and stop at the first gap.
    /// Runs are counted, never loaded, because their rows can carry a whole route.
    /// Workouts load in windows that double, and only from a period without runs.
    nonisolated static func homeStreak(using context: ModelContext, weekly: Bool, now: Date = Date(),
                                       calendar: Calendar = .current, onLoad: ((Int) -> Void)? = nil) throws -> Int {
        let component: Calendar.Component = weekly ? .weekOfYear : .day
        guard let current = calendar.dateInterval(of: component, for: now) else { return 0 }
        var period = current
        var workouts: [WorkoutSession] = []
        var loadedFrom = Date.distantFuture
        var window = 8, count = 0
        while true {
            let start = period.start, end = period.end
            var active = try context.fetchCount(FetchDescriptor<RunningSession>(
                predicate: #Predicate { $0.date >= start && $0.date < end })) > 0
            if !active {
                if start < loadedFrom {
                    let lower = calendar.date(byAdding: component, value: -window, to: start) ?? .distantPast
                    workouts = try context.fetch(FetchDescriptor<WorkoutSession>(
                        predicate: #Predicate { $0.date >= lower && $0.date < end }))
                    onLoad?(workouts.count)
                    loadedFrom = lower
                    window *= 2
                }
                active = workouts.contains { $0.date >= start && $0.date < end && WorkoutStatistics.hasActivity($0) }
            }
            if active { count += 1 }
            else if start != current.start { break }
            guard let previous = calendar.dateInterval(of: component, for: start.addingTimeInterval(-1)),
                  previous.start < start else { break }
            period = previous
        }
        return count
    }

    /// Both streaks start at the most recent recorded activity, even after a gap.
    /// No achievement needs more than 54 weeks, so older history is not read.
    /// What cannot be read counts as no activity. That can only shorten a streak, and the next finish counts it again.
    static func streaks(using context: ModelContext, calendar: Calendar = .current) -> (daily: Int, weekly: Int) {
        let newestRun = Result { try newestRun(in: context) }
        let newestWorkout = Result { try newestWorkout(after: try? newestRun.get(), in: context) }
        guard let latest = [try? newestRun.get(), try? newestWorkout.get()].compactMap({ $0 }).max() else { return (0, 0) }
        func week(of date: Date) -> DateComponents {
            calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        }

        var workouts: [WorkoutSession] = []
        if case .success = newestWorkout {
            let start = calendar.date(byAdding: .weekOfYear, value: -weeklyThresholds.max()! - 1, to: latest) ?? .distantPast
            workouts = (try? context.fetch(FetchDescriptor(predicate: #Predicate { $0.date >= start }))) ?? []
        }
        let workoutDays = Dictionary(grouping: workouts) { calendar.startOfDay(for: $0.date) }
        let workoutWeeks = Dictionary(grouping: workouts) { week(of: $0.date) }

        // A run can hold its whole route. Read four weeks at a time, only where no workout counts, and keep the dates.
        var runDays = Set<Date>(), runWeeks = Set<DateComponents>(), pagesRead = Set<Int>()
        func readRuns(near date: Date) {
            guard case .success = newestRun else { return }
            let page = 28.0 * 86_400, age = latest.timeIntervalSince(date) / page
            // 0.3 of a page is over 8 days, so the date's whole week is read even across a page edge.
            for index in Int(age - 0.3)...Int(age + 0.3) where pagesRead.insert(index).inserted {
                let end = latest.addingTimeInterval(-page * Double(index)), start = latest.addingTimeInterval(-page * Double(index + 1))
                autoreleasepool {
                    let runs = FetchDescriptor<RunningSession>(predicate: #Predicate { $0.date >= start && $0.date <= end })
                    for run in (try? context.fetch(runs)) ?? [] {
                        runDays.insert(calendar.startOfDay(for: run.date))
                        runWeeks.insert(week(of: run.date))
                    }
                }
            }
        }
        func isActive(_ date: Date, workouts: [WorkoutSession]?, hasRun: () -> Bool) -> Bool {
            if hasRun() || workouts?.contains(where: WorkoutStatistics.hasActivity) == true { return true }
            readRuns(near: date)
            return hasRun()
        }

        var daily = 0
        var day = calendar.startOfDay(for: latest)
        while daily < dailyThresholds.max()!, isActive(day, workouts: workoutDays[day], hasRun: { runDays.contains(day) }) {
            daily += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        var weekly = 0
        var cursor = latest
        while weekly < weeklyThresholds.max()!,
              isActive(cursor, workouts: workoutWeeks[week(of: cursor)], hasRun: { runWeeks.contains(week(of: cursor)) }) {
            weekly += 1
            guard let previous = calendar.date(byAdding: .weekOfYear, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return (daily, weekly)
    }

    private static func newestRun(in context: ModelContext) throws -> Date? {
        var newest = FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        // A limited read can miss unsaved deletions and date changes.
        newest.fetchLimit = context.hasChanges ? nil : 1
        return try context.fetch(newest).first?.date
    }

    /// The newest performed workout, or nil if the run is at least as new.
    private static func newestWorkout(after run: Date?, in context: ModelContext) throws -> Date? {
        var newest = FetchDescriptor<WorkoutSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        var limit = context.hasChanges ? Int.max : 8
        var checked = Set<PersistentIdentifier>()
        // Unchecked plans can be newer than the last performed workout, so widen until one counts.
        while true {
            newest.fetchLimit = limit
            let page = try context.fetch(newest)
            for workout in page where checked.insert(workout.persistentModelID).inserted {
                if let run, workout.date <= run { return nil }
                if WorkoutStatistics.hasActivity(workout) { return workout.date }
            }
            if page.count < limit { return nil }
            limit *= 4
        }
    }
}

private extension StreakService {
    static func reportAchievements(dailyStreak: Int, weeklyStreak: Int) {
        // Load existing player achievement states so we only report improvements
        GameCenterService.shared.performWithCommunityConsent(prepare: { ready in
            GKAchievement.loadAchievements { existing, error in
                ready((existing, error))
            }
        }, submit: { (result: ([GKAchievement]?, Error?)) in
            let (existing, error) = result
            if let error { print("GameCenter: Load achievements failed: \(error)") }
            let map: [String: GKAchievement] = Dictionary(uniqueKeysWithValues: (existing ?? []).map { ach in
                (ach.identifier, ach)
            })

            var toReport: [GKAchievement] = []

            func consider(id: String, percent: Double) {
                let clamped = max(0.0, min(100.0, percent))
                let current = map[id]?.percentComplete ?? 0.0
                let alreadyCompleted = map[id]?.isCompleted ?? false
                // Only report if progress increased
                if clamped > current + 0.001 {
                    let a = GKAchievement(identifier: id)
                    a.percentComplete = clamped
                    // Only show banner when transitioning to 100% for the first time
                    a.showsCompletionBanner = (!alreadyCompleted && current < 100.0 && clamped >= 100.0)
                    toReport.append(a)
                }
            }

            for t in dailyThresholds {
                let id = String(format: "streak_days_%03d", t)
                consider(id: id, percent: (Double(dailyStreak) / Double(t)) * 100.0)
            }

            for t in weeklyThresholds {
                let id = String(format: "streak_weeks_%03d", t)
                consider(id: id, percent: (Double(weeklyStreak) / Double(t)) * 100.0)
            }

            if !toReport.isEmpty {
                GKAchievement.report(toReport) { error in
                    if let error { print("GameCenter: Failed to report streak achievements: \(error)") }
                }
            }
        })
    }
}
