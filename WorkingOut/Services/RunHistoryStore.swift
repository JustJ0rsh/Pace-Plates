import Foundation
import SwiftData

@MainActor
enum RunHistoryStore {
    struct Page {
        let sessions: [RunningSession]
        let matchingCount: Int
        let totalCount: Int
    }

    static func locationCandidates(_ page: ArraySlice<RunningSession>, cached: [PersistentIdentifier: String]) -> [RunningSession] {
        var candidates: [RunningSession] = []
        for session in page where cached[session.persistentModelID] == nil && !session.locations.isEmpty {
            candidates.append(session)
            if candidates.count == 3 { break }
        }
        return candidates
    }

    static func chartDomain(days: Int, today: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let midnight = calendar.startOfDay(for: today)
        let start = calendar.date(byAdding: .day, value: 1 - days, to: midnight) ?? midnight
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight
        return start...tomorrow
    }

    static func chartDescriptor(domain: ClosedRange<Date>, activity: String?) -> FetchDescriptor<RunningSession> {
        let filter = predicate(start: domain.lowerBound, end: domain.upperBound, activity: activity, query: "")
        return FetchDescriptor(predicate: filter, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    static func chartSummary(_ sessions: [RunningSession], unit: String, calendar: Calendar = .current)
        -> (daily: [DailyActivityPoint], longest: Double) {
        let label = UnitConverter.canonicalDistanceUnit(unit)
        var totals: [Date: Double] = [:]
        var longest: Double?
        for session in sessions {
            let distance = UnitConverter.distance(session.distance, from: session.distanceUnit, to: unit)
            totals[calendar.startOfDay(for: session.date), default: 0] += distance
            let displayed = label == unit ? distance : UnitConverter.distance(session.distance, from: session.distanceUnit, to: label)
            if longest.map({ $0 < displayed }) ?? true { longest = displayed }
        }
        let daily = totals.map { DailyActivityPoint(date: $0.key, value: $0.value) }.sorted { $0.date < $1.date }
        return (daily, longest ?? 0)
    }

    static func session(recordID: PersistentIdentifier, context: ModelContext) throws -> RunningSession? {
        var descriptor = FetchDescriptor<RunningSession>(predicate: #Predicate { $0.persistentModelID == recordID })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    static func session(healthUUID: String, context: ModelContext) throws -> RunningSession? {
        var descriptor = FetchDescriptor<RunningSession>(predicate: #Predicate { $0.healthWorkoutUUID == healthUUID })
        descriptor.fetchLimit = 2
        let matches = try context.fetch(descriptor)
        return matches.count == 1 ? matches[0] : nil
    }

    static func fetch(context: ModelContext, search: String, range: HistoryRange,
                      activity: String?, limit: Int, now: Date = Date()) throws -> Page {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start: Date
        switch range {
        case .all: start = .distantPast
        case .days30: start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        case .months3: start = calendar.date(byAdding: .month, value: -3, to: today) ?? today
        case .year1: start = calendar.date(byAdding: .year, value: -1, to: today) ?? today
        }
        let end = range == .all ? Date.distantFuture : (calendar.date(byAdding: .day, value: 1, to: today) ?? now)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = predicate(start: start, end: end, activity: activity, query: query)
        var descriptor = FetchDescriptor<RunningSession>(predicate: filter,
            sortBy: [SortDescriptor(\.date, order: .reverse)])
        let pageSize = max(1, limit)
        descriptor.fetchLimit = pageSize
        let sessions = try context.fetch(descriptor)
        let total = try context.fetchCount(FetchDescriptor<RunningSession>())
        // A short page already contains every match. Keep the unfiltered count
        // independent, even for restored dates outside the all-time bounds.
        let matching = sessions.count < pageSize || sessions.count == total
            ? sessions.count
            : try context.fetchCount(FetchDescriptor(predicate: filter))
        return Page(sessions: sessions, matchingCount: matching, totalCount: total)
    }

    private static func predicate(start: Date, end: Date, activity: String?, query: String) -> Predicate<RunningSession> {
        if query.isEmpty && activity == nil {
            return #Predicate { $0.date >= start && $0.date < end }
        }
        let type = activity ?? ""
        let allTypes = activity == nil
        let stairs = type == "stairClimbing"
        if query.isEmpty {
            return #Predicate { session in
                session.date >= start && session.date < end &&
                (session.activityType == type || (stairs && session.activityType == "stairStepper"))
            }
        }
        let labels = ["running": "Run", "walking": "Walk", "hiking": "Hike",
                      "cycling": "Cycle", "rowing": "Row", "elliptical": "Elliptical",
                      "stairStepper": "Stair Stepper", "stairClimbing": "Stair Climbing"]
        let matchingTypes = labels.filter { $0.value.localizedCaseInsensitiveContains(query) }.map(\.key)
        return #Predicate { session in
            session.date >= start && session.date < end &&
            (allTypes || session.activityType == type || (stairs && session.activityType == "stairStepper")) &&
            (session.activityType.localizedStandardContains(query) ||
             matchingTypes.contains(session.activityType) ||
             (session.notes?.localizedStandardContains(query) ?? false))
        }
    }
}
