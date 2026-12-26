#if DEBUG
import Foundation
import SwiftData

@MainActor
enum RunPlanRegressionChecks {
    static func run() throws {
        let schema = Schema([RunningPlan.self, RunningPlanSession.self, RunningSession.self,
                             TrainingPlan.self, PlannedSession.self, AIConversation.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false
        let assistant = RunAssistantService.shared
        let training = TrainingPlanService.shared
        var checks = 0
        func require(_ passed: Bool, _ message: String) throws {
            if !passed { throw NSError(domain: "RunPlanChecks", code: checks, userInfo: [NSLocalizedDescriptionKey: message]) }
            checks += 1
        }
        guard let template = RunPlanCatalog.allTemplates.first(where: { $0.id == "3mi_hybrid" }) else { throw CocoaError(.fileReadUnknown) }
        var profile = RunAssistantProfile.default
        profile.daysPerWeek = 3
        for weekday in 1...7 {
            profile.longRunWeekday = weekday
            for days in 3...6 {
                var schedule = profile
                schedule.daysPerWeek = days
                let week = assistant.blueprintsForTemplate(template, profile: schedule, context: context)
                    .filter { $0.weekIndex == 0 && $0.sessionType != "rest" }
                try require(week.count == days && Set(week.map(\.scheduledWeekday)).count == days
                            && week.filter { $0.sessionType == "long" }.map(\.scheduledWeekday) == [weekday],
                            "Expected \(days) distinct workouts with the long run on weekday \(weekday)")
                if days == 3 {
                    try require(week.map(\.sessionType).sorted() == ["easy", "interval", "long"],
                                "Hybrid week must keep an easy day when the long run moves")
                }
            }
        }
        let draft = RunAssistantAIService.PlanDraft(
            name: template.name, style: template.style, targetDistanceMeters: template.targetDistanceMeters,
            primaryGoal: template.primaryGoal, durationWeeks: 1, daysPerWeek: 1, prompt: "Test",
            sessions: [
                .init(weekIndex: 0, dayIndex: 0, scheduledWeekday: 1, sessionType: "easy",
                      targetDistanceMeters: 1609, targetDurationSeconds: 600, intensityLevel: "easy"),
                .init(weekIndex: 0, dayIndex: 1, scheduledWeekday: 2, sessionType: "rest", intensityLevel: "easy")
            ]
        )
        try draft.validate()
        for value in [Double.infinity, .nan, 0, -1] {
            var invalid = draft
            invalid.targetDistanceMeters = value
            try require((try? invalid.validate()) == nil, "Reject invalid plan distances")
            for key in [\RunPlanSessionBlueprint.targetDistanceMeters, \.targetDurationSeconds, \.targetPaceMinPerMile] {
                invalid = draft
                invalid.sessions[0][keyPath: key] = value
                try require((try? invalid.validate()) == nil, "Reject invalid session targets")
            }
        }
        var overflow = draft
        overflow.sessions[0].targetDurationSeconds = .infinity
        do {
            try RunAssistantAIService.shared.saveDraft(overflow, profile: profile, context: context, activate: true)
            try require(false, "A duration overflow must stop the save")
        } catch RunAssistantAIService.AIError.invalidSchema {
            let count = try context.fetchCount(FetchDescriptor<RunningPlan>())
            try require(!context.hasChanges && count == 0,
                        "Reject overflow before touching the store")
        }
        var paceProfile = profile
        paceProfile.currentAveragePaceMinPerMile = 0
        context.insert(RunningSession(distance: 1, distanceUnit: "mi", duration: 600, activityType: "running"))
        for _ in 0..<2 {
            context.insert(RunningSession(distance: 1, distanceUnit: "mi", duration: 180, activityType: "cycling"))
        }
        try context.save()
        let mixed = assistant.blueprintsForTemplate(template, profile: paceProfile, context: context)
        try require(mixed.first { $0.sessionType == "easy" }?.targetPaceMinPerMile == 10.8,
                    "Non-running activities must not contribute to the fallback training pace")
        let source = RunningPlan(name: "Existing", style: "hybrid", targetDistanceMeters: 1000,
                                 primaryGoal: "fitness", durationWeeks: 1, daysPerWeek: 3, startDate: Date(), isActive: true)
        context.insert(source)
        let rest = RunningPlanSession(plan: source, weekIndex: 0, dayIndex: 0, scheduledDate: Date(), sessionType: "rest", intensityLevel: "easy")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let done = RunningPlanSession(plan: source, weekIndex: 0, dayIndex: 1, scheduledDate: tomorrow, sessionType: "interval",
                                      intensityLevel: "hard", status: "completed", completedRunSessionID: UUID())
        context.insert(rest)
        context.insert(done)
        source.sessions = [rest, done]
        try context.save()
        let moved = assistant.moveRestDay(planID: source.id, weekIndex: 0, fromWeekday: RunAssistantWeekday.weekday(of: Date()),
                                         toWeekday: RunAssistantWeekday.weekday(of: tomorrow), context: context)
        try require(!moved && done.sessionType == "interval" && done.completedRunSessionID != nil && rest.sessionType == "rest",
                    "A rest-day swap must preserve a completed session")
        func newPlan(id: UUID = UUID()) -> RunningPlan {
            RunningPlan(id: id, name: "Other", style: "hybrid", targetDistanceMeters: 1000,
                        primaryGoal: "fitness", durationWeeks: 1, daysPerWeek: 3, startDate: Date())
        }
        let replacement = newPlan()
        let failed = assistant.savePlan(replacement, inserting: [], activate: true, context: context) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try context.save()
        let reopened = try ModelContext(container).fetch(FetchDescriptor<RunningPlan>())
        try require(!failed && reopened.count == 1 && reopened.first?.id == source.id && reopened.first?.isActive == true,
                    "A failed save must neither leave a draft nor deactivate the previous plan")
        let duplicate = newPlan(id: source.id)
        context.insert(duplicate)
        try context.save()
        try require(!assistant.setActivePlan(source.id, context: context) && !duplicate.isActive && source.isActive,
                    "Activating an ambiguous ID must preserve both rows")
        try require(training.syncRunningPlan(duplicate, context: context) == nil, "Ambiguous plans cannot create a new projection")
        try require(training.paceMinutesPerMile(":") == nil && training.paceMinutesPerMile("8:99") == nil,
                    "Reject invalid pace components")
        #if canImport(FoundationModels)
        let json = #"{"title":"Run","overview":"Test","unit":"lbs","guidance":"Test","weeks":[{"title":"One","days":[{"title":"Easy","type":"runEasy","items":[{"name":"Run","pace":"Pace: 8:00"}]}]}]}"#
        let conversation = AIConversation(mode: "plan", goal: "test", prompt: "", response: "", model: "test", structuredPlanJSON: json)
        context.insert(conversation)
        try context.save()
        let first = training.createOrUpdateAIPlan(conversation: conversation, templates: [], context: context)
        let second = training.createOrUpdateAIPlan(conversation: conversation, templates: [], context: context)
        let projected = try ModelContext(container).fetch(FetchDescriptor<PlannedSession>())
        try require(first != nil && first === second && projected.count == 1 && projected.first?.targetPaceMinPerMile == 8,
                    "A labeled pace must survive projection and retry without duplicating a session")
        #endif
    }
}
#endif
