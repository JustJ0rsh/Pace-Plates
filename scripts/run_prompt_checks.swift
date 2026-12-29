import Foundation
import SwiftData

// The runner adds this file to the end of RunAssistantAIService.swift, so it can reach the private prompt code,
// and reads the time from RunPromptChecks.now instead of the clock.

/// Stands in for Health, so the checks never open it.
@MainActor final class HealthKitManager {
    static let shared = HealthKitManager()
    func fetchRecentRuns(limit: Int) async throws -> [HKWorkout] { [] }
    func getBodyWeight() async throws -> Double? { 181.4 }
    nonisolated static func recordedDistanceMeters(for workout: HKWorkout) -> Double { 0 }
}

extension RunAssistantAIService {
    /// The prompt before this change, which got every run and weight, newest first. Not used by the app.
    /// If you change the prompt on purpose, make the same change here.
    func oldPrompt(style: String, profile: RunAssistantProfile, runs: [RunningSession], weights: [WeightEntry], compact: Bool) async -> String {
        let now = Date()
        let activities = runs.filter { $0.date <= now && $0.duration.isFinite && $0.duration > 0 && $0.distance.isFinite && $0.distance > 0 }
        let running = activities.filter(\.isRunningActivity)
        let recentRuns = running.prefix(24)
        let calendar = Calendar.current

        let latestWeight = weights.first

        let recentCount = recentRuns.count
        let totalDistanceMiles = recentRuns.reduce(0.0) { $0 + miles(for: $1) }
        let totalDurationMinutes = recentRuns.reduce(0.0) { $0 + ($1.duration / 60.0) }
        let longestRunMiles = recentRuns.map { miles(for: $0) }.max()
        let paceValues = recentRuns.compactMap { paceMinPerMile(for: $0) }
        let medianPace = median(paceValues)
        let fastestPace = paceValues.min()
        let avgHeartRate = average(recentRuns.compactMap(\.avgHeartRate))
        let avgCadence = average(recentRuns.compactMap(\.avgCadence))
        let avgAscent = average(recentRuns.compactMap(\.totalAscent))
        let localActivityMix = activityMixSummary(activities.prefix(24).map { run in
            let cleaned = run.activityType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return cleaned.isEmpty ? "running" : cleaned
        })

        let start4Weeks = calendar.date(byAdding: .day, value: -28, to: Date()) ?? Date()
        let runs4Weeks = running.filter { $0.date >= start4Weeks }
        let miles4Weeks = runs4Weeks.reduce(0.0) { $0 + miles(for: $1) }
        let avgWeeklyMiles = miles4Weeks / 4.0
        let activeDays4Weeks = Set(runs4Weeks.map { calendar.startOfDay(for: $0.date) }).count

        let daysPerWeek = max(1, min(profile.daysPerWeek, 7))
        let longRunWeekday = max(1, min(profile.longRunWeekday, 7))
        let target = String(format: "%.0f", profile.targetDistanceMiles)

        let profileDeltaPace: String = {
            let delta = profile.paceGoalMinPerMile - profile.currentAveragePaceMinPerMile
            if !delta.isFinite { return "n/a" }
            let sign = delta <= 0 ? "faster" : "slower"
            return "\(String(format: "%.2f", abs(delta))) min/mi \(sign)"
        }()

        var hkSummary = "HealthKit unavailable"
        if HKHealthStore.isHealthDataAvailable() {
            async let hkRunsTask = (try? await HealthKitManager.shared.fetchRecentRuns(limit: 24)) ?? []
            async let hkWeightTask = try? await HealthKitManager.shared.getBodyWeight()
            let hkRuns = await hkRunsTask
            let hkWeight = await hkWeightTask

            let hkDurationMinutes = hkRuns.reduce(0.0) { $0 + ($1.duration / 60.0) }
            #if canImport(HealthKit)
            let hkDistanceMiles = hkRuns.reduce(0.0) { $0 + hkMiles(for: $1) }
            let hkMix = activityMixSummary(hkRuns.map { hkActivityLabel($0.workoutActivityType) })
            #else
            let hkDistanceMiles = 0.0
            let hkMix = "n/a"
            #endif

            hkSummary = """
            HealthKit cardio workouts: \(hkRuns.count), total distance: \(String(format: "%.1f", hkDistanceMiles)) mi, total duration: \(String(format: "%.0f", hkDurationMinutes)) min, activity mix: [\(hkMix)], body weight (lb): \(hkWeight.map { String(format: "%.1f", $0) } ?? "n/a")
            """
        }

        let profilePrompt = """
STYLE: \(style)
TARGET: \(target) mile(s)
ABILITY: \(profile.abilityLevel)
DAYS_PER_WEEK: \(daysPerWeek)
LONG_RUN_WEEKDAY: \(longRunWeekday)
PRIMARY_GOAL: \(profile.goalFocus)
CURRENT_AVERAGE_PACE_MIN_PER_MILE: \(String(format: "%.2f", profile.currentAveragePaceMinPerMile))
PACE_GOAL_MIN_PER_MILE: \(String(format: "%.2f", profile.paceGoalMinPerMile))
"""

        if compact {
            return """
Create a progressive running plan.
Follow the app schema exactly.

\(profilePrompt)
LOCAL_LAST_4_WEEKS_MILES: \(String(format: "%.1f", miles4Weeks))
LOCAL_AVG_WEEKLY_MILES: \(String(format: "%.1f", avgWeeklyMiles))
LOCAL_MEDIAN_PACE: \(formatPace(medianPace))
LOCAL_ACTIVITY_MIX: \(localActivityMix)
HK: \(hkSummary)

Rules:
- durationWeeks should be between 6 and 12.
- Use weeks 0...(durationWeeks-1).
- Include exactly 7 sessions per week (weekday 1...7 exactly once).
- Include exactly DAYS_PER_WEEK non-rest sessions per week.
- Keep one long run on LONG_RUN_WEEKDAY when possible.
- Use concise notes (max 1 short sentence).
"""
        }

        return """
Create a progressive running plan for a couch-to-distance assistant.
Use the response schema provided by the app.

\(profilePrompt)

RUNNING_PROFILE_CONTEXT:
- Goal focus: \(profile.goalFocus)
- Ability level: \(profile.abilityLevel)
- Days per week preference: \(daysPerWeek)
- Long run day preference: \(weekdayAbbreviation(longRunWeekday))
- Current profile pace: \(String(format: "%.2f", profile.currentAveragePaceMinPerMile)) min/mi
- Target profile pace: \(String(format: "%.2f", profile.paceGoalMinPerMile)) min/mi
- Pace delta to goal: \(profileDeltaPace)

LOCAL_RUNNING_CONTEXT:
- Local runs analyzed: \(recentCount)
- Local total distance: \(String(format: "%.1f", totalDistanceMiles)) mi
- Local total duration: \(String(format: "%.0f", totalDurationMinutes)) min
- Local longest session: \(longestRunMiles.map { String(format: "%.2f mi", $0) } ?? "n/a")
- Local median pace: \(formatPace(medianPace))
- Local fastest pace: \(formatPace(fastestPace))
- Local avg heart rate: \(avgHeartRate.map { "\(String(format: "%.0f", $0)) bpm" } ?? "n/a")
- Local avg cadence: \(avgCadence.map { "\(String(format: "%.0f", $0)) spm" } ?? "n/a")
- Local avg ascent: \(avgAscent.map { "\(String(format: "%.0f", $0)) m" } ?? "n/a")
- Local activity mix (all cardio): \(localActivityMix)
- Last 4 weeks total distance: \(String(format: "%.1f", miles4Weeks)) mi
- Last 4 weeks average weekly distance: \(String(format: "%.1f", avgWeeklyMiles)) mi
- Last 4 weeks active run days: \(activeDays4Weeks)

BODY_CONTEXT:
- Latest local weight: \(latestWeight.map { String(format: "%.1f %@", $0.weight, $0.weightUnit) } ?? "n/a")
- \(hkSummary)

Rules:
- Use weeks 0...(durationWeeks-1)
- Keep durationWeeks between 6 and 12 unless user profile clearly requires otherwise.
- Include only weekday values 1..7
- Include exactly DAYS_PER_WEEK non-rest sessions per week.
- Fill all non-training weekdays with rest sessions so each week has all 7 days.
- Spread non-rest sessions across the week and avoid clustering all training at the start of the week.
- Keep one long run on LONG_RUN_WEEKDAY whenever possible.
- Include progression with occasional deload and final taper/test week
- Use realistic distances/paces for ability level
- Start week 1 paces near CURRENT_AVERAGE_PACE_MIN_PER_MILE before progressing.
- Week over week, push pace slightly faster (harder sessions first) toward the pace goal.
- Keep easy/recovery slower than tempo/interval while still trending faster over the plan.
"""
    }
}

@MainActor enum RunPromptChecks {
    nonisolated(unsafe) static var now = Foundation.Date(timeIntervalSinceReferenceDate: 0)
    nonisolated private static let day: TimeInterval = 86_400
    private static let styles = ["speed", "endurance", "hybrid"]

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
    }

    /// Hands out random dates, all different unless `ties` is set.
    private struct Dates {
        let boundary: Date, days: Double, ties: Bool
        var used: Set<Date> = []
        mutating func next(_ g: inout Random) -> Date {
            var date = boundary
            switch Int.random(in: 0..<12, using: &g) {
            case 0: break
            case 1: date = Date(timeIntervalSinceReferenceDate: boundary.timeIntervalSinceReferenceDate.nextDown)
            case 2: date = Date(timeIntervalSinceReferenceDate: boundary.timeIntervalSinceReferenceDate.nextUp)
            default:
                let age = Double.random(in: -days / 12...days, using: &g) // some are in the future
                date = now.addingTimeInterval(-(ties ? (age / days * 12).rounded() * days / 12 : age) * day)
            }
            while !ties && !used.insert(date).inserted { date.addTimeInterval(-7) }
            return date
        }
    }

    private static func context(_ url: URL) throws -> ModelContext {
        let schema = Schema([RunningPlan.self, RunningPlanSession.self, RunningSession.self, WeightEntry.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        context.autosaveEnabled = false
        return context
    }

    private static func run(_ date: Date, _ g: inout Random) -> RunningSession {
        let run = RunningSession(date: date, distance: g.chance(15) ? 0 : Double.random(in: 1...20, using: &g), distanceUnit: g.chance(40) ? "mi" : "km",
                                 duration: g.chance(15) ? 0 : Double.random(in: 300...9000, using: &g), locations: Data(repeating: 7, count: 800),
                                 activityType: ["running", "running", " Running ", "walking", "hiking", "cycling", "rowing", ""].randomElement(using: &g)!)
        if g.chance(60) { run.avgHeartRate = Double.random(in: 90...190, using: &g) }
        if g.chance(40) { run.avgCadence = Double.random(in: 140...190, using: &g) }
        if g.chance(40) { run.totalAscent = Double.random(in: 0...900, using: &g) }
        return run
    }

    private static func weight(_ date: Date, _ g: inout Random) -> WeightEntry {
        WeightEntry(date: date, weight: Double.random(in: 50...250, using: &g), weightUnit: g.chance(30) ? "kg" : "lbs")
    }

    private static func everyRun(_ context: ModelContext) throws -> [RunningSession] {
        try context.fetch(FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
    }
    private static func everyWeight(_ context: ModelContext) throws -> [WeightEntry] {
        try context.fetch(FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
    }

    /// Unsaved additions, edits and deletions. The newest records are the likeliest to change.
    private static func edit(_ context: ModelContext, _ dates: inout Dates, _ g: inout Random) throws {
        let onlyDelete = g.chance(40)
        for (index, run) in try everyRun(context).enumerated() where g.chance(index < 26 ? 25 : 8) {
            switch onlyDelete ? 0 : Int.random(in: 0..<4, using: &g) {
            case 0: context.delete(run)
            case 1: run.distance = g.chance(30) ? 0 : run.distance + 1
            case 2: run.duration = g.chance(30) ? 0 : run.duration + 60
            default: run.date = dates.next(&g)
            }
        }
        for (index, entry) in try everyWeight(context).enumerated() where g.chance(index < 2 ? 50 : 10) {
            switch onlyDelete ? 0 : Int.random(in: 0..<3, using: &g) {
            case 0: context.delete(entry)
            case 1: entry.weight += 1
            default: entry.date = dates.next(&g)
            }
        }
        for _ in 0..<Int.random(in: 0...3, using: &g) { context.insert(run(dates.next(&g), &g)) }
        if g.chance(40) { context.insert(weight(dates.next(&g), &g)) }
    }

    /// Every way of keeping the first `count` when the records at that place share a date.
    private static func choices<T>(_ items: [T], _ count: Int, date: (T) -> Date) -> [[T]] {
        guard items.count > count else { return [items] }
        let last = date(items[count - 1])
        let before = items.filter { date($0) > last }, tied = items.filter { date($0) == last }, after = items.filter { date($0) < last }
        func pick(_ rest: ArraySlice<T>, _ needed: Int) -> [[T]] {
            guard needed > 0, let first = rest.first else { return needed == 0 ? [[]] : [] }
            return pick(rest.dropFirst(), needed - 1).map { [first] + $0 } + pick(rest.dropFirst(), needed)
        }
        // The rest go last, because the four-week totals still count them.
        return pick(tied[...], count - before.count).map { chosen in
            before + chosen + tied.filter { item in !chosen.contains { ($0 as AnyObject) === (item as AnyObject) } } + after
        }
    }

    /// The runner reads Core Data's log of this to see how many runs were loaded.
    static func buildOnePromptFromALongHistory(_ url: URL) async throws {
        var g = Random(state: 1)
        try autoreleasepool {
            let context = try context(url)
            for index in 0..<300 { context.insert(run(now.addingTimeInterval(-Double(index) * 2 * day), &g)) }
            for index in 0..<300 { context.insert(weight(now.addingTimeInterval(-Double(index) * 2 * day), &g)) }
            try context.save()
        }
        _ = await RunAssistantAIService.shared.buildPrompt(style: "hybrid", profile: .default, context: try context(url), compact: false)
    }

    static func main() async throws {
        var count = 0
        func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
            count += 1
            if !condition { throw NSError(domain: "RunPromptChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message()]) }
        }
        let service = RunAssistantAIService.shared, zone = NSTimeZone.default, files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("run-prompt-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { NSTimeZone.default = zone; try? files.removeItem(at: directory) }
        var seen: [String: Int] = [:]

        // Each time is less than 28 days after that zone's clocks changed. The first two fall in the hour that was skipped.
        let times = [("America/New_York", 2026, 4, 5, 2, 30), ("Europe/Berlin", 2026, 4, 26, 2, 30), ("America/New_York", 2026, 11, 20, 0, 0),
                     ("Pacific/Auckland", 2026, 4, 20, 23, 59), ("Asia/Kolkata", 2026, 7, 1, 12, 0)]
        for (index, time) in times.enumerated() {
            NSTimeZone.default = TimeZone(identifier: time.0)!
            let calendar = Calendar.current
            try check(calendar.timeZone.identifier == time.0, "the calendar follows the time zone")
            now = calendar.date(from: DateComponents(year: time.1, month: time.2, day: time.3, hour: time.4, minute: time.5))!
            let boundary = calendar.date(byAdding: .day, value: -28, to: now)!
            for seed in 0..<48 {
                // Half the histories have equal dates, half have unsaved edits, and so a quarter have both.
                let ties = seed % 2 == 1, edits = seed % 4 >= 2, name = "\(time.0) seed \(seed)"
                var g = Random(state: UInt64(index * 1000 + seed))
                var dates = Dates(boundary: boundary, days: [40, 120, 400][seed % 3], ties: ties)
                let url = directory.appendingPathComponent("\(index)-\(seed).store")
                try autoreleasepool {
                    let context = try context(url)
                    for _ in 0..<(seed < 4 ? 0 : Int.random(in: 1...90, using: &g)) { context.insert(run(dates.next(&g), &g)) }
                    for _ in 0..<(seed < 4 ? 0 : Int.random(in: 0...12, using: &g)) { context.insert(weight(dates.next(&g), &g)) }
                    try context.save()
                }
                let context = try context(url)
                if edits { try edit(context, &dates, &g) }

                var profile = RunAssistantProfile.default
                profile.daysPerWeek = Int.random(in: 3...6, using: &g)
                profile.longRunWeekday = Int.random(in: 1...7, using: &g)
                // Ask first, so the whole history is not already loaded.
                var prompts: [(String, Bool, String)] = []
                for style in styles { for compact in [false, true] {
                    prompts.append((style, compact, await service.buildPrompt(style: style, profile: profile, context: context, compact: compact)))
                } }
                let runs = try everyRun(context), weights = try everyWeight(context)
                // With equal dates and unsaved edits the old order changed from one read to the next, so any order counts.
                let free = ties && edits
                let usable = runs.filter { $0.date <= now && $0.duration > 0 && $0.distance > 0 }
                let runChoices = free ? choices(usable.filter(\.isRunningActivity), 24, date: \.date) : [runs]
                let mixChoices = free ? choices(usable, 24, date: \.date) : [runs], weightChoices = free ? choices(weights, 1, date: \.date) : [weights]
                for (style, compact, prompt) in prompts {
                    // The activity mix covers all cardio and has its own 24, so its ties are separate from the runs' ties.
                    func split(_ text: String) -> (mix: [Substring], rest: [Substring]) {
                        let lines = text.split(separator: "\n")
                        func isMix(_ line: Substring) -> Bool { line.hasPrefix("LOCAL_ACTIVITY_MIX") || line.hasPrefix("- Local activity mix") }
                        return (lines.filter(isMix), lines.filter { !isMix($0) })
                    }
                    var mixMatched = false
                    for runs in mixChoices where !mixMatched {
                        mixMatched = split(await service.oldPrompt(style: style, profile: profile, runs: runs, weights: weights, compact: compact)).mix == split(prompt).mix
                    }
                    try check(mixMatched, "\(name), \(style), compact \(compact): the activity mix changed")
                    var matched = false
                    for runs in runChoices where !matched { for weights in weightChoices where !matched {
                        let old = await service.oldPrompt(style: style, profile: profile, runs: runs, weights: weights, compact: compact)
                        matched = split(old).rest == split(prompt).rest
                    } }
                    try check(matched, "\(name), \(style), compact \(compact): the prompt changed\n\(prompt)")
                }

                func saw(_ what: String, _ condition: Bool) { if condition { seen[what, default: 0] += 1 } }
                let newest = runs.prefix(24)
                saw("an empty history", runs.isEmpty && weights.isEmpty)
                saw("runs without time or distance in the newest 24", runs.count > 24 && newest.contains { $0.duration == 0 || $0.distance == 0 })
                saw("over 24 runs in four weeks", runs.filter { $0.date >= boundary }.count > 24)
                saw("future runs", runs.contains { $0.date > now })
                saw("a future weight", weights.first.map { $0.date > now } ?? false)
                saw("a run on the four-week boundary", runs.contains { $0.date == boundary && $0.duration > 0 && $0.distance > 0 })
                saw("a tie at run 24", runs.count > 24 && runs[23].date == runs[24].date)
                saw("a tie for the latest weight", weights.count > 1 && weights[0].date == weights[1].date)
                saw("unsaved additions", !context.insertedModelsArray.isEmpty)
                saw("unsaved edits", !context.changedModelsArray.isEmpty)
                saw("unsaved deletions", !context.deletedModelsArray.isEmpty)
            }
        }
        for what in ["an empty history", "runs without time or distance in the newest 24", "over 24 runs in four weeks", "future runs", "a future weight",
                     "a run on the four-week boundary", "a tie at run 24", "a tie for the latest weight", "unsaved additions", "unsaved edits", "unsaved deletions"] {
            try check(seen[what, default: 0] >= 5, "too few histories had \(what): \(seen[what, default: 0])")
        }
        print("Run prompt: \(count) checks passed")
    }
}

@main enum RunPromptCheckRunner {
    static func main() async {
        // Every history keeps its store open, and a simulator process starts with a limit of 256 files.
        var files = rlimit()
        getrlimit(RLIMIT_NOFILE, &files)
        files.rlim_cur = min(4096, files.rlim_max)
        setrlimit(RLIMIT_NOFILE, &files)
        do {
            if let index = CommandLine.arguments.firstIndex(of: "--long-history") {
                try await RunPromptChecks.buildOnePromptFromALongHistory(URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            } else {
                try await RunPromptChecks.main()
            }
        } catch { print("FAILED: \(error)"); exit(1) }
    }
}
