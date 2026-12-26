import Foundation

/// Centralized prompt construction for AI fitness coaching
/// Keeps prompts concise to avoid context window overflow
enum AIPromptBuilder {
    static let maxPromptChars = 3500
    private static let poundsPerKilogram = 2.20462
    
    // MARK: - Core Instructions
    
    static func baseCoachInstructions() -> String {
        "You are a concise fitness/nutrition coach. Provide practical, varied guidance. Tailor advice to the listed equipment and prefer exercises from the user's library. Keep responses actionable."
    }
    
    // MARK: - Conversation Prompts
    
    static func buildConversationPrompt(
        goal: String,
        question: String,
        weightUnit: String,
        distanceUnit: String,
        userStats: WorkoutPlanGenerator.UserStats,
        equipment: String? = nil,
        conversationContext: String? = nil,
        maxChars: Int = maxPromptChars
    ) -> String {
        let cleanedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let questionBlock = "Question: \(cleanedQuestion)"
        let requiredHeader = [
            baseCoachInstructions(),
            "Goal: \(goal) | Units: \(weightUnit), \(distanceUnit)"
        ]

        // Optional sections are kept in reader-friendly order. When the prompt
        // needs to shrink, low-priority history is removed before current stats
        // or the user's question.
        var optionalSections: [(key: String, lines: [String])] = []

        if let eq = equipment?.trimmingCharacters(in: .whitespacesAndNewlines), !eq.isEmpty {
            optionalSections.append(("equipment", ["Equipment: \(eq)"]))
        }

        optionalSections.append(("stats", formatUserStats(userStats, compact: true)))
        optionalSections.append((
            "nutrition",
            ["Nutrition math rule: if using g/kg and body weight is in lb, convert lb ÷ \(poundsPerKilogram) first. Never treat lb as kg."]
        ))
        if let base = userStats.typicalRunDistance {
            optionalSections.append((
                "typicalRun",
                ["Typical run distance: \(String(format: "%.1f", base)) \(distanceUnit)"]
            ))
        }
        if let longTarget = userStats.suggestedLongRunDistance {
            optionalSections.append((
                "longRun",
                ["Long run target this week: ~\(String(format: "%.1f", longTarget)) \(distanceUnit)"]
            ))
        }
        optionalSections.append((
            "strength",
            ["For strength suggestions: list 5–6 distinct exercises with 'sets x reps @ weight \(weightUnit)'. Use last working weight when available; otherwise use conservative e1RM-derived loads. Round to \(weightUnit == "kg" ? "2.5 kg" : "5 lb") and keep first-week increases ≤5%."]
        ))
        if let conversationContext, !conversationContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            optionalSections.append((
                "conversation",
                [
                    "Conversation context:",
                    conversationContext,
                    "Stay consistent with that prior context. Avoid repeating the entire history unless it changes the answer."
                ]
            ))
        }

        func renderedPrompt() -> String {
            let optionalLines = optionalSections.flatMap { $0.lines }
            return (requiredHeader + optionalLines + ["", questionBlock]).joined(separator: "\n")
        }

        let limit = max(256, maxChars)
        let trimOrder = [
            "conversation",
            "longRun",
            "typicalRun",
            "strength",
            "nutrition",
            "stats",
            "equipment"
        ]

        var prompt = renderedPrompt()
        for key in trimOrder where prompt.count > limit {
            optionalSections.removeAll(where: { $0.key == key })
            prompt = renderedPrompt()
        }

        if prompt.count <= limit {
            return prompt
        }

        // The current question is the highest-priority content. If it alone is
        // unusually long, return it intact and let the model-context guard apply
        // only its much larger global cap.
        let compact = ([requiredHeader.last ?? ""] + ["", questionBlock]).joined(separator: "\n")
        if compact.count <= limit {
            return compact
        }
        return questionBlock
    }
    
    // MARK: - Plan Generation Prompts
    
    static func buildPlanPrompt(
        goal: String,
        context: String,
        weightUnit: String,
        distanceUnit: String,
        userStats: WorkoutPlanGenerator.UserStats
    ) -> String {
        var lines: [String] = []
        
        lines.append("Create a 1-week training plan.")
        lines.append("Goal: \(goal) | Units: \(weightUnit), \(distanceUnit)")
        if !context.isEmpty { lines.append("Context: \(context)") }
        
        lines.append(contentsOf: formatUserStats(userStats, compact: false))
        if let base = userStats.typicalRunDistance {
            lines.append("Typical run distance: \(String(format: "%.1f", base)) \(distanceUnit)")
        }
        if let longTarget = userStats.suggestedLongRunDistance {
            lines.append("Suggested long run this week: ~\(String(format: "%.1f", longTarget)) \(distanceUnit)")
        }
        
        lines.append("")
        if userStats.experienceLevel == "beginner" {
            lines.append("User is NEW to working out. Choose beginner-friendly exercises (machines, bodyweight, dumbbells). Start with lower weights, 2-3 sets, 10-15 reps. Include rest days.")
        } else {
            lines.append("User is EXPERIENCED. Include compound lifts, varied rep schemes, and 4-6 training days.")
        }
        
        lines.append("Strength days: 5–6 exercises (2–3 compound + 2–3 accessories). All exercises per day must be distinct (no duplicates).")
        lines.append("Use exercises from the user's library when possible. Include 1–2 rest/recovery days.")
        lines.append("For EACH strength item, include 'sets x reps @ weight \(weightUnit)'.")
        lines.append("Weights: Base values on the Exercise baselines listed below. Prefer the last working weight for that rep range; if unavailable, derive from e1RM conservatively and round to \(weightUnit == "kg" ? "2.5 kg" : "5 lb").")
        lines.append("Progression: keep first-week increases small (≤5% above last working weight) and never exceed e1RM. Avoid unrealistic numbers.")
        
        if let avgPace = userStats.avgRecentPace { lines.append("Running baseline: \(avgPace). Use this to set easy/tempo/interval/long run paces.") }
        if let base = userStats.typicalRunDistance {
            let incrUnit = distanceUnit.lowercased().contains("km") ? "km" : "mi"
            let baseStr = String(format: "%.1f", base)
            lines.append("Use \(baseStr) \(distanceUnit) for easy runs; set long run ~10–15% above that. Round run distances to 0.5 \(incrUnit) increments.")
        }
        
        return clamp(lines.joined(separator: "\n"))
    }

    // MARK: - Helper Methods
    
    private static func formatUserStats(_ stats: WorkoutPlanGenerator.UserStats, compact: Bool) -> [String] {
        var lines: [String] = []
        
        lines.append("Experience Level: \(stats.experienceLevel == "beginner" ? "New to Working Out (Beginner)" : "Experienced")")
        
        if let weight = stats.latestWeight {
            let weightLine: String
            if stats.weightUnit.lowercased() == "lbs" {
                let kg = weight / poundsPerKilogram
                weightLine = "Weight: \(String(format: "%.1f", weight)) lbs (\(String(format: "%.1f", kg)) kg)"
            } else if stats.weightUnit.lowercased() == "kg" {
                let lbs = weight * poundsPerKilogram
                weightLine = "Weight: \(String(format: "%.1f", weight)) kg (\(String(format: "%.1f", lbs)) lbs)"
            } else {
                weightLine = "Weight: \(String(format: "%.1f", weight)) \(stats.weightUnit)"
            }
            lines.append(weightLine)
        }
        
        if compact {
            if let pace = stats.avgRecentPace { lines.append("Avg running pace (recent): \(pace)") }
            if stats.runSessions > 0 {
                lines.append("Runs last 14d: \(stats.runSessions), distance: \(String(format: "%.1f", stats.totalDistance)) \(stats.distanceUnit)")
            }
            return lines
        }
        
        if let steps = stats.todaySteps, steps > 0 {
            lines.append("Today's steps: \(steps)")
        }
        if stats.workoutSessions > 0 {
            lines.append("Recent training (14d): \(stats.workoutSessions) sessions")
            if stats.totalLifted > 0 {
                lines.append("Volume: \(String(format: "%.0f", stats.totalLifted)) \(stats.weightUnit)")
            }
        }
        if stats.weeklyRunSessions > 0 || stats.runSessions > 0 || stats.recentHealthKitRuns > 0 {
            let weekStr = "This week: \(stats.weeklyRunSessions) runs, \(String(format: "%.1f", stats.weeklyDistance)) \(stats.distanceUnit)"
            lines.append("Cardio — \(weekStr)")
            let last14 = "Last 14d: \(stats.runSessions) runs, \(String(format: "%.1f", stats.totalDistance)) \(stats.distanceUnit)"
            lines.append(last14)
            if stats.recentHealthKitRuns > 0 { lines.append("Imported HealthKit runs (14d): \(stats.recentHealthKitRuns)") }
            if let pace = stats.avgRecentPace { lines.append("Avg pace (recent): \(pace)") }
        }
        if !stats.exerciseLibrary.isEmpty {
            lines.append("\nAvailable exercises (library):")
            for name in stats.exerciseLibrary.prefix(30) { lines.append("- \(name)") }
        }
        if !stats.exerciseBaselines.isEmpty {
            lines.append("\nExercise baselines (recent performance):")
            for baseline in stats.exerciseBaselines.prefix(5) {
                guard let estimate = Int(exactly: baseline.e1rm.rounded(.towardZero)) else { continue }
                let recent = baseline.lastByReps.sorted { $0.key < $1.key }
                    .compactMap { reps, weight in
                        Int(exactly: weight.rounded(.towardZero)).map { "\(reps)x@\($0)" }
                    }
                    .prefix(3)
                    .joined(separator: ", ")
                lines.append("- \(baseline.name): e1RM ~\(estimate) \(stats.weightUnit) (\(recent))")
            }
        }
        return lines
    }

    static func clamp(_ text: String) -> String {
        text.count <= maxPromptChars ? text : String(text.prefix(maxPromptChars))
    }
}
