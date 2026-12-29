import Foundation
import SwiftData
#if canImport(HealthKit)
import HealthKit
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
final class RunAssistantAIService {
    static let shared = RunAssistantAIService()

    struct PlanDraft {
        var name: String
        var style: String
        var targetDistanceMeters: Double
        var primaryGoal: String
        var durationWeeks: Int
        var daysPerWeek: Int
        var prompt: String?
        var isBuiltIn: Bool { prompt == nil }
        var sessions: [RunPlanSessionBlueprint]

        func validate() throws {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIError.invalidSchema("AI plan name is missing.")
            }
            guard targetDistanceMeters.isFinite, targetDistanceMeters > 0 else {
                throw AIError.invalidSchema("AI plan distance is invalid.")
            }
            for session in sessions {
                let distance = session.targetDistanceMeters
                let duration = session.targetDurationSeconds
                guard distance?.isFinite != false, duration?.isFinite != false,
                      session.targetPaceMinPerMile.map({ $0.isFinite && $0 > 0 }) ?? true,
                      session.sessionType == "rest" || ((distance ?? 0) > 0 && (duration ?? 0) > 0) else {
                    throw AIError.invalidSchema("AI session targets are missing or invalid.")
                }
            }
        }
    }

    enum AIError: Error, LocalizedError {
        case unavailable(String)
        case invalidResponse
        case invalidSchema(String)
        case saveFailed

        var errorDescription: String? {
            switch self {
            case let .unavailable(message):
                return message
            case .invalidResponse:
                return "The generated response could not be parsed as plan JSON."
            case let .invalidSchema(message):
                return message
            case .saveFailed:
                return "The running plan couldn’t be saved. Please try again."
            }
        }
    }

    private init() {}

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private var hasPrewarmedSession = false

    private static let coachInstructions = """
    You are a running coach that creates safe, progressive training plans.
    Follow the provided schema exactly.
    Keep notes concise, practical, and non-medical.
    """

    @available(iOS 26, *)
    private static func generationOptions(
        sampling: GenerationOptions.SamplingMode,
        temperature: Double
    ) -> GenerationOptions {
        #if compiler(>=6.4)
        return GenerationOptions(
            samplingMode: sampling,
            temperature: temperature
        )
        #else
        return GenerationOptions(
            sampling: sampling,
            temperature: temperature
        )
        #endif
    }
    #endif

    func prewarmIfPossible() {
        guard AIProviderManager.currentStatus().canGenerateNow else {
            return
        }

        #if AI_FOUNDATION_AVAILABLE
        if #available(iOS 26, *) {
            #if canImport(FoundationModels)
            guard !hasPrewarmedSession else { return }
            let session = LanguageModelSession(instructions: Self.coachInstructions)
            session.prewarm()
            hasPrewarmedSession = true
            #endif
        }
        #endif
    }

    func generateDraft(
        style: String,
        profile: RunAssistantProfile,
        context: ModelContext,
        onStreamChunk: (@MainActor (String) -> Void)? = nil
    ) async throws -> PlanDraft {
        let status = AIProviderManager.currentStatus()
        guard status.canGenerateNow else {
            throw AIError.unavailable(status.unavailableDescription)
        }

        let detailedPrompt = await buildPrompt(style: style, profile: profile, context: context, compact: false)
        var promptUsed = detailedPrompt

        prewarmIfPossible()

        let decoded: AIRunPlanPayload
        do {
            decoded = try await generateGuidedPayload(
                prompt: detailedPrompt,
                onStreamChunk: onStreamChunk
            )
        } catch {
            if isModelContextOverflow(error) {
                let compactPrompt = await buildPrompt(style: style, profile: profile, context: context, compact: true)
                promptUsed = compactPrompt
                do {
                    decoded = try await generateGuidedPayload(
                        prompt: compactPrompt,
                        onStreamChunk: onStreamChunk
                    )
                } catch {
                    if isModelContextOverflow(error) {
                        let fallback = fallbackDraft(style: style, profile: profile, context: context)
                        return try applyPaceGoalProgression(fallback, profile: profile, context: context)
                    }
                    throw error
                }
            } else {
                throw error
            }
        }

        let normalized = normalizePayload(decoded, profile: profile)
        let baseDraft = draftFromPayload(normalized, prompt: promptUsed)
        try baseDraft.validate()
        return try applyPaceGoalProgression(baseDraft, profile: profile, context: context)
    }

    @discardableResult
    func saveDraft(
        _ draft: PlanDraft,
        profile: RunAssistantProfile,
        context: ModelContext,
        activate: Bool
    ) throws -> RunningPlan {
        try draft.validate()
        let startDate = Calendar.current.startOfDay(for: Date())
        let plan = RunningPlan(
            name: draft.name,
            source: draft.isBuiltIn ? "built_in" : "ai",
            style: draft.style,
            targetDistanceMeters: draft.targetDistanceMeters,
            primaryGoal: draft.primaryGoal,
            durationWeeks: draft.durationWeeks,
            daysPerWeek: draft.daysPerWeek,
            startDate: startDate,
            isActive: false,
            isArchived: false,
            createdAt: Date(),
            updatedAt: Date(),
            profileSnapshotJSON: profile.asJSONString(),
            aiPrompt: draft.prompt
        )
        guard RunAssistantService.shared.savePlan(plan, inserting: draft.sessions, activate: activate, context: context) else {
            throw AIError.saveFailed
        }
        return plan
    }

    // MARK: - Prompting

    private func buildPrompt(style: String, profile: RunAssistantProfile, context: ModelContext, compact: Bool) async -> String {
        let now = Date()
        let isUsable: (RunningSession) -> Bool = {
            $0.date <= now && $0.duration.isFinite && $0.duration > 0 && $0.distance.isFinite && $0.distance > 0
        }
        let activities = newest(24, by: \RunningSession.date, in: context, where: isUsable)
        let recentRuns = newest(24, by: \RunningSession.date, in: context,
                                matching: #Predicate { $0.activityType.localizedStandardContains("run") },
                                where: { isUsable($0) && $0.isRunningActivity })
        let calendar = Calendar.current

        let latestWeight = newest(1, by: \WeightEntry.date, in: context).first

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
        let runs4Weeks = ((try? context.fetch(HomeHistory.runs(since: start4Weeks))) ?? [])
            .filter { isUsable($0) && $0.isRunningActivity }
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

    /// Reads only the newest records that count, because each run can carry its whole route.
    private func newest<Model: PersistentModel>(
        _ count: Int, by date: KeyPath<Model, Date> & Sendable, in context: ModelContext,
        matching predicate: Predicate<Model>? = nil, where isIncluded: (Model) -> Bool = { _ in true }
    ) -> [Model] {
        // The store applies the limit before unsaved edits and deletions, so each of those could hide one record.
        let unsaved = context.changedModelsArray.count + context.deletedModelsArray.count
        var limit = count
        while true {
            var descriptor = FetchDescriptor<Model>(predicate: predicate, sortBy: [SortDescriptor(date, order: .reverse)])
            descriptor.fetchLimit = limit + unsaved
            let page = (try? context.fetch(descriptor)) ?? []
            let included = page.prefix(limit).filter(isIncluded)
            if included.count >= count || page.count < limit { return Array(included.prefix(count)) }
            limit *= 4
        }
    }

    private func isModelContextOverflow(_ error: Error) -> Bool {
        let details = "\(error.localizedDescription) \(String(describing: error))".lowercased()
        let markers = [
            "context size",
            "context window",
            "maximum context",
            "model context",
            "prompt is too long",
            "input is too long",
            "exceeds context"
        ]
        return markers.contains(where: { details.contains($0) })
    }

    private func miles(for run: RunningSession) -> Double {
        UnitConverter.distance(run.distance, from: run.distanceUnit, to: "mi")
    }

    private func paceMinPerMile(for run: RunningSession) -> Double? {
        let milesValue = miles(for: run)
        guard milesValue > 0, run.duration > 0 else { return nil }
        return (run.duration / 60.0) / milesValue
    }

    private func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sum = values.reduce(0.0, +)
        return sum / Double(values.count)
    }

    private func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        if sorted.count.isMultiple(of: 2) {
            let upper = sorted.count / 2
            return (sorted[upper - 1] + sorted[upper]) / 2.0
        }
        return sorted[sorted.count / 2]
    }

    private func activityMixSummary(_ labels: [String]) -> String {
        guard !labels.isEmpty else { return "n/a" }
        let counts = Dictionary(grouping: labels, by: { $0 }).mapValues(\.count)
        let ordered = counts.sorted { lhs, rhs in
            lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
        }
        return ordered.prefix(4).map { "\($0.key): \($0.value)" }.joined(separator: ", ")
    }

    #if canImport(HealthKit)
    private func hkMiles(for workout: HKWorkout) -> Double {
        HealthKitManager.recordedDistanceMeters(for: workout) / 1609.34
    }

    private func hkActivityLabel(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "running"
        case .walking: return "walking"
        case .hiking: return "hiking"
        case .cycling: return "cycling"
        case .rowing: return "rowing"
        case .elliptical: return "elliptical"
        case .stairClimbing: return "stairs"
        default: return "other"
        }
    }
    #endif

    private func goalForStyle(_ style: String) -> String {
        if style.contains("speed") { return "speed" }
        if style.contains("endurance") { return "endurance" }
        return "hybrid"
    }

    private func defaultDistanceMiles(
        sessionType: String,
        weekIndex: Int,
        durationWeeks: Int,
        profile: RunAssistantProfile
    ) -> Double {
        let base = max(0.8, profile.targetDistanceMiles / Double(max(profile.daysPerWeek, 1)))
        let progress = durationWeeks <= 1 ? 0.0 : Double(weekIndex) / Double(durationWeeks - 1)
        let scale: Double
        switch sessionType {
        case "interval": scale = 0.9
        case "tempo": scale = 1.0
        case "long": scale = 1.5
        case "recovery": scale = 0.75
        default: scale = 1.0
        }
        return max(0.4, (base * scale) * (0.9 + (0.25 * progress)))
    }

    private func defaultSessionNote(for sessionType: String, index: Int) -> String {
        switch sessionType {
        case "interval":
            return index.isMultiple(of: 2) ? "Keep recoveries controlled between reps." : "Focus on even splits and strong form."
        case "tempo":
            return index.isMultiple(of: 2) ? "Run comfortably hard, avoid sprinting early." : "Stay steady and finish with good posture."
        case "long":
            return "Keep effort easy and conversational."
        case "recovery":
            return "Very easy effort to absorb training load."
        case "easy":
            return index.isMultiple(of: 2) ? "Relaxed pace, light stride." : "Smooth aerobic effort with controlled breathing."
        default:
            return "Complete this session at the planned effort."
        }
    }

    private func generateGuidedPayload(
        prompt: String,
        onStreamChunk: (@MainActor (String) -> Void)?
    ) async throws -> AIRunPlanPayload {
        #if AI_FOUNDATION_AVAILABLE
        if #available(iOS 26, *) {
            #if canImport(FoundationModels)
            let session = LanguageModelSession(instructions: Self.coachInstructions)
            var previousPreview = ""
            var emittedPreview = ""
            var lastRawContent: GeneratedContent? = nil

            let stream = session.streamResponse(
                to: prompt,
                generating: AIRunPlanGeneratedPayload.self,
                options: Self.generationOptions(
                    sampling: .random(probabilityThreshold: 0.70),
                    temperature: 0.30
                )
            )

            for try await snapshot in stream {
                if Task.isCancelled { throw CancellationError() }
                lastRawContent = snapshot.rawContent

                guard let onStreamChunk else { continue }
                let preview = runPlanStreamPreview(from: snapshot.rawContent, fallback: previousPreview)
                let delta = AIStreamSmoothing.appendableDelta(previous: emittedPreview, current: preview)
                previousPreview = preview
                guard !delta.isEmpty else { continue }

                emittedPreview += delta
                for piece in AIStreamSmoothing.wordChunked(delta, maxChunkChars: 50) {
                    onStreamChunk(piece)
                }
            }

            guard let lastRawContent else { throw AIError.invalidResponse }

            let generated = try AIRunPlanGeneratedPayload(lastRawContent)
            return payloadFromGenerated(generated)
            #else
            throw AIError.unavailable("Apple Intelligence is not available in this build.")
            #endif
        }
        #endif
        throw AIError.unavailable("Apple Intelligence is not available on this device.")
    }

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private func runPlanStreamPreview(from rawContent: GeneratedContent, fallback: String) -> String {
        guard let data = rawContent.jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return fallback
        }

        let durationWeeks = max(1, min(PlanPreviewValue.int(root["durationWeeks"]) ?? 1, 24))
        var lines: [String] = []
        let planName = PlanPreviewValue.string(root["planName"])
        if !planName.isEmpty {
            lines.append(planName)
        } else {
            lines.append("Generating running plan...")
        }

        var summaryParts: [String] = []
        summaryParts.append("\(durationWeeks) weeks")
        let style = PlanPreviewValue.string(root["style"])
        if !style.isEmpty {
            summaryParts.append(style.replacingOccurrences(of: "_", with: " ").capitalized)
        }
        if let daysPerWeek = PlanPreviewValue.int(root["daysPerWeek"]) {
            summaryParts.append("\(daysPerWeek) days/week")
        }
        lines.append(summaryParts.joined(separator: " • "))
        lines.append("")

        if let sessionsValue = root["sessions"] as? [Any] {
            var bucketed: [Int: [Int: [StreamPreviewSession]]] = [:]
            var renderedAnySession = false

            for value in sessionsValue {
                guard let parsed = parsePreviewSession(value) else { continue }
                let session = normalizedPreviewSession(parsed, durationWeeks: durationWeeks)
                bucketed[session.weekIndex, default: [:]][session.weekday, default: []].append(session)
            }

            let orderedWeeks = bucketed.keys.sorted()
            for week in orderedWeeks {
                if renderedAnySession {
                    lines.append("")
                }
                lines.append("Week \(week + 1)")

                let dayBuckets = bucketed[week] ?? [:]
                let orderedDays = dayBuckets.keys.sorted()
                for weekday in orderedDays {
                    guard let candidates = dayBuckets[weekday],
                          let selected = preferredPreviewSession(from: candidates) else { continue }

                    lines.append(previewLine(for: selected))
                    renderedAnySession = true

                    if let note = selected.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                        lines.append("  \(note)")
                    }
                }
            }

            if !renderedAnySession {
                lines.append("Building week-by-week sessions...")
            }
        }

        let rendered = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rendered.isEmpty ? fallback : rendered
    }
    #endif

    private func normalizePayload(_ payload: AIRunPlanPayload, profile: RunAssistantProfile) -> AIRunPlanPayload {
        var normalized = payload
        normalized.durationWeeks = max(1, min(payload.durationWeeks, 24))
        normalized.daysPerWeek = max(1, min(profile.daysPerWeek, 7))
        normalized.targetDistanceMiles = max(payload.targetDistanceMiles, max(1.0, profile.targetDistanceMiles))

        let validTypes = Set(["easy", "interval", "tempo", "long", "recovery", "rest"])
        let validIntensity = Set(["easy", "moderate", "hard"])
        let baselinePace = (profile.currentAveragePaceMinPerMile.isFinite && profile.currentAveragePaceMinPerMile > 0)
            ? profile.currentAveragePaceMinPerMile
            : 12.0

        let cleanedSessions = payload.sessions.enumerated().map { index, item in
            var session = item
            session.weekIndex = max(0, min(item.weekIndex, normalized.durationWeeks - 1))
            session.weekday = max(1, min(item.weekday, 7))

            if !validTypes.contains(session.sessionType) {
                session.sessionType = "easy"
            }
            if !validIntensity.contains(session.intensityLevel) {
                session.intensityLevel = session.sessionType == "interval" || session.sessionType == "tempo" ? "hard" : "easy"
            }

            if session.sessionType == "rest" {
                session.targetDistanceMiles = nil
                session.targetDurationMinutes = nil
                session.targetPaceMinPerMile = nil
                session.intensityLevel = "easy"
                session.notes = "Rest day"
                return session
            }

            let distanceMiles = (session.targetDistanceMiles ?? 0) > 0
                ? (session.targetDistanceMiles ?? 0)
                : defaultDistanceMiles(
                    sessionType: session.sessionType,
                    weekIndex: session.weekIndex,
                    durationWeeks: normalized.durationWeeks,
                    profile: profile
                )
            session.targetDistanceMiles = max(0.4, distanceMiles)

            if let pace = session.targetPaceMinPerMile {
                session.targetPaceMinPerMile = pace.isFinite && pace > 0 ? min(max(pace, 5.0), 20.0) : nil
            }

            let paceForDuration = session.targetPaceMinPerMile ?? baselinePace
            if (session.targetDurationMinutes ?? 0) <= 0 {
                session.targetDurationMinutes = max(12, (session.targetDistanceMiles ?? 1.0) * paceForDuration)
            }

            let cleanedNote = session.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanedNote?.isEmpty ?? true {
                session.notes = defaultSessionNote(for: session.sessionType, index: index)
            } else {
                session.notes = cleanedNote
            }
            return session
        }

        var seenSessionKeys: Set<String> = []
        let deduplicated = cleanedSessions
            .sorted(by: { lhs, rhs in
                if lhs.weekIndex == rhs.weekIndex {
                    if lhs.weekday == rhs.weekday {
                        if lhs.sessionType == rhs.sessionType {
                            return (lhs.targetDistanceMiles ?? 0) > (rhs.targetDistanceMiles ?? 0)
                        }
                        return sessionTypeRank(lhs.sessionType) < sessionTypeRank(rhs.sessionType)
                    }
                    return lhs.weekday < rhs.weekday
                }
                return lhs.weekIndex < rhs.weekIndex
            })
            .filter { session in
                let key = sessionDedupKey(session)
                return seenSessionKeys.insert(key).inserted
            }

        let coveredSessions = ensureWeekdayCoverage(
            sessions: deduplicated,
            durationWeeks: normalized.durationWeeks
        )
        normalized.sessions = alignSessionsToProfileWeekdays(
            sessions: coveredSessions,
            durationWeeks: normalized.durationWeeks,
            profile: profile
        )
        return normalized
    }

    private func sessionDedupKey(_ session: AIRunPlanPayload.Session) -> String {
        let distance = session.targetDistanceMiles.map { String(format: "%.2f", $0) } ?? "nil"
        let duration = session.targetDurationMinutes.map { String(format: "%.2f", $0) } ?? "nil"
        let pace = session.targetPaceMinPerMile.map { String(format: "%.2f", $0) } ?? "nil"
        return "\(session.weekIndex)|\(session.weekday)|\(session.sessionType)|\(distance)|\(duration)|\(pace)"
    }

    private func ensureWeekdayCoverage(
        sessions: [AIRunPlanPayload.Session],
        durationWeeks: Int
    ) -> [AIRunPlanPayload.Session] {
        var bucketed: [Int: [Int: [AIRunPlanPayload.Session]]] = [:]
        for session in sessions {
            bucketed[session.weekIndex, default: [:]][session.weekday, default: []].append(session)
        }

        var result: [AIRunPlanPayload.Session] = []
        for week in 0..<durationWeeks {
            for weekday in 1...7 {
                let candidates = bucketed[week]?[weekday] ?? []
                if candidates.isEmpty {
                    result.append(restPlaceholder(weekIndex: week, weekday: weekday))
                } else {
                    result.append(preferredSession(from: candidates))
                }
            }
        }

        return result.sorted(by: { lhs, rhs in
            if lhs.weekIndex == rhs.weekIndex {
                if lhs.weekday == rhs.weekday {
                    return sessionTypeRank(lhs.sessionType) < sessionTypeRank(rhs.sessionType)
                }
                return lhs.weekday < rhs.weekday
            }
            return lhs.weekIndex < rhs.weekIndex
        })
    }

    private func alignSessionsToProfileWeekdays(
        sessions: [AIRunPlanPayload.Session],
        durationWeeks: Int,
        profile: RunAssistantProfile
    ) -> [AIRunPlanPayload.Session] {
        let targetDays = preferredTrainingWeekdays(
            daysPerWeek: profile.daysPerWeek,
            longRunWeekday: profile.longRunWeekday
        )

        let baselinePace = (profile.currentAveragePaceMinPerMile.isFinite && profile.currentAveragePaceMinPerMile > 0)
            ? profile.currentAveragePaceMinPerMile
            : 12.0

        var bucketed: [Int: [Int: [AIRunPlanPayload.Session]]] = [:]
        for session in sessions {
            bucketed[session.weekIndex, default: [:]][session.weekday, default: []].append(session)
        }

        var output: [AIRunPlanPayload.Session] = []
        let longRunDay = min(max(profile.longRunWeekday, 1), 7)

        for week in 0..<durationWeeks {
            var trainingSessions = (bucketed[week] ?? [:])
                .values
                .compactMap { preferredSession(from: $0) }
                .filter { $0.sessionType != "rest" }

            trainingSessions.sort(by: { lhs, rhs in
                let leftRank = sessionTypeRank(lhs.sessionType)
                let rightRank = sessionTypeRank(rhs.sessionType)
                if leftRank != rightRank { return leftRank < rightRank }

                let leftDistance = lhs.targetDistanceMiles ?? 0
                let rightDistance = rhs.targetDistanceMiles ?? 0
                if leftDistance != rightDistance { return leftDistance > rightDistance }

                return (lhs.targetDurationMinutes ?? 0) > (rhs.targetDurationMinutes ?? 0)
            })

            if trainingSessions.isEmpty {
                trainingSessions.append(
                    fallbackTrainingSession(
                        weekIndex: week,
                        weekday: longRunDay,
                        isLongRun: false,
                        durationWeeks: durationWeeks,
                        baselinePace: baselinePace,
                        profile: profile,
                        index: 0
                    )
                )
            }

            var selectedTraining = Array(trainingSessions.prefix(targetDays.count))
            while selectedTraining.count < targetDays.count {
                let nextDay = targetDays[selectedTraining.count]
                selectedTraining.append(
                    fallbackTrainingSession(
                        weekIndex: week,
                        weekday: nextDay,
                        isLongRun: nextDay == longRunDay,
                        durationWeeks: durationWeeks,
                        baselinePace: baselinePace,
                        profile: profile,
                        index: selectedTraining.count
                    )
                )
            }

            var assignedByDay: [Int: AIRunPlanPayload.Session] = [:]

            if let longIndex = selectedTraining.firstIndex(where: { $0.sessionType == "long" }) {
                var longSession = selectedTraining.remove(at: longIndex)
                longSession.weekIndex = week
                longSession.weekday = longRunDay
                assignedByDay[longRunDay] = longSession
            }

            let remainingDays = targetDays.filter { assignedByDay[$0] == nil }
            for (day, selected) in zip(remainingDays, selectedTraining) {
                var session = selected
                session.weekIndex = week
                session.weekday = day
                assignedByDay[day] = session
            }

            for day in 1...7 {
                output.append(assignedByDay[day] ?? restPlaceholder(weekIndex: week, weekday: day))
            }
        }
        return output
    }

    private func preferredTrainingWeekdays(daysPerWeek: Int, longRunWeekday: Int) -> [Int] {
        let validDays = min(max(daysPerWeek, 1), 7)
        let clampedLong = min(max(longRunWeekday, 1), 7)

        var selected: [Int] = [clampedLong]
        let spreadOrder = [2, 4, 6, 3, 5, 7, 1]
        for day in spreadOrder where day != clampedLong {
            if selected.count >= validDays { break }
            selected.append(day)
        }

        return selected.sorted()
    }

    private func fallbackTrainingSession(
        weekIndex: Int,
        weekday: Int,
        isLongRun: Bool,
        durationWeeks: Int,
        baselinePace: Double,
        profile: RunAssistantProfile,
        index: Int
    ) -> AIRunPlanPayload.Session {
        let type = isLongRun ? "long" : "easy"
        let distance = defaultDistanceMiles(
            sessionType: type,
            weekIndex: weekIndex,
            durationWeeks: durationWeeks,
            profile: profile
        )

        let pace = min(max(baselinePace + (isLongRun ? 0.35 : 0.60), 5.0), 20.0)
        let duration = max(12, distance * pace)

        return AIRunPlanPayload.Session(
            weekIndex: weekIndex,
            weekday: weekday,
            sessionType: type,
            targetDistanceMiles: distance,
            targetDurationMinutes: duration,
            targetPaceMinPerMile: pace,
            intensityLevel: isLongRun ? "moderate" : "easy",
            notes: defaultSessionNote(for: type, index: index)
        )
    }

    private func preferredSession(from candidates: [AIRunPlanPayload.Session]) -> AIRunPlanPayload.Session {
        candidates.sorted(by: { lhs, rhs in
            let leftRank = sessionTypeRank(lhs.sessionType)
            let rightRank = sessionTypeRank(rhs.sessionType)
            if leftRank != rightRank { return leftRank < rightRank }

            let leftDistance = lhs.targetDistanceMiles ?? 0
            let rightDistance = rhs.targetDistanceMiles ?? 0
            if leftDistance != rightDistance { return leftDistance > rightDistance }

            let leftDuration = lhs.targetDurationMinutes ?? 0
            let rightDuration = rhs.targetDurationMinutes ?? 0
            if leftDuration != rightDuration { return leftDuration > rightDuration }

            return (lhs.notes ?? "") < (rhs.notes ?? "")
        }).first ?? restPlaceholder(weekIndex: 0, weekday: 1)
    }

    private func restPlaceholder(weekIndex: Int, weekday: Int) -> AIRunPlanPayload.Session {
        AIRunPlanPayload.Session(
            weekIndex: weekIndex,
            weekday: weekday,
            sessionType: "rest",
            targetDistanceMiles: nil,
            targetDurationMinutes: nil,
            targetPaceMinPerMile: nil,
            intensityLevel: "easy",
            notes: "Rest day"
        )
    }

    private func sessionTypeRank(_ type: String) -> Int {
        switch type {
        case "long": return 0
        case "interval": return 1
        case "tempo": return 2
        case "easy": return 3
        case "recovery": return 4
        case "rest": return 5
        default: return 6
        }
    }

    private func weekdayAbbreviation(_ weekday: Int) -> String {
        let symbols = Calendar.current.shortWeekdaySymbols
        let index = max(0, min(symbols.count - 1, weekday - 1))
        return symbols.indices.contains(index) ? symbols[index] : "Day \(weekday)"
    }

    private func formatPace(_ minPerMile: Double?) -> String {
        guard let minPerMile else { return "n/a" }
        return formatPace(minPerMile)
    }

    private func formatPace(_ minPerMile: Double) -> String {
        guard minPerMile > 0, let totalSeconds = Int(exactly: (minPerMile * 60).rounded()) else { return "--:--/mi" }
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d/mi", mins, secs)
    }

    private struct StreamPreviewSession {
        var weekIndex: Int
        var weekday: Int
        var sessionType: String
        var targetDistanceMiles: Double?
        var targetDurationMinutes: Double?
        var targetPaceMinPerMile: Double?
        var notes: String?
    }

    private func parsePreviewSession(_ value: Any) -> StreamPreviewSession? {
        guard let dictionary = value as? [String: Any] else { return nil }
        let type = PlanPreviewValue.string(dictionary["sessionType"])
        let notes = PlanPreviewValue.string(dictionary["notes"])
        return StreamPreviewSession(
            weekIndex: PlanPreviewValue.int(dictionary["weekIndex"]) ?? 0,
            weekday: PlanPreviewValue.int(dictionary["weekday"]) ?? 1,
            sessionType: type.isEmpty ? "easy" : type,
            targetDistanceMiles: PlanPreviewValue.double(dictionary["targetDistanceMiles"]),
            targetDurationMinutes: PlanPreviewValue.double(dictionary["targetDurationMinutes"]),
            targetPaceMinPerMile: PlanPreviewValue.double(dictionary["targetPaceMinPerMile"]),
            notes: notes.isEmpty ? nil : notes
        )
    }

    private func normalizedPreviewSession(_ session: StreamPreviewSession, durationWeeks: Int) -> StreamPreviewSession {
        var normalized = session
        normalized.weekIndex = max(0, min(session.weekIndex, durationWeeks - 1))
        normalized.weekday = max(1, min(session.weekday, 7))

        let validTypes = Set(["easy", "interval", "tempo", "long", "recovery", "rest"])
        if !validTypes.contains(normalized.sessionType) {
            normalized.sessionType = "easy"
        }
        return normalized
    }

    private func preferredPreviewSession(from candidates: [StreamPreviewSession]) -> StreamPreviewSession? {
        candidates.sorted(by: { lhs, rhs in
            let leftRank = sessionTypeRank(lhs.sessionType)
            let rightRank = sessionTypeRank(rhs.sessionType)
            if leftRank != rightRank { return leftRank < rightRank }

            let leftDistance = lhs.targetDistanceMiles ?? 0
            let rightDistance = rhs.targetDistanceMiles ?? 0
            if leftDistance != rightDistance { return leftDistance > rightDistance }

            let leftDuration = lhs.targetDurationMinutes ?? 0
            let rightDuration = rhs.targetDurationMinutes ?? 0
            if leftDuration != rightDuration { return leftDuration > rightDuration }

            return (lhs.notes ?? "") < (rhs.notes ?? "")
        }).first
    }

    private func previewLine(for session: StreamPreviewSession) -> String {
        var line = "\(weekdayAbbreviation(session.weekday)) • \(session.sessionType.capitalized)"
        if let distance = session.targetDistanceMiles {
            line += " • \(String(format: "%.2f", distance)) mi"
        }
        if let duration = session.targetDurationMinutes {
            line += " • \(String(format: "%.0f", duration)) min"
        }
        if let pace = session.targetPaceMinPerMile {
            line += " @ \(formatPace(pace))"
        }
        return line
    }

    private func draftFromPayload(_ payload: AIRunPlanPayload, prompt: String) -> PlanDraft {
        let sessions: [RunPlanSessionBlueprint] = payload.sessions.map { item in
            RunPlanSessionBlueprint(
                weekIndex: item.weekIndex,
                dayIndex: item.weekday,
                scheduledWeekday: item.weekday,
                sessionType: item.sessionType,
                targetDistanceMeters: item.targetDistanceMiles.map { $0 * 1609.34 },
                targetDurationSeconds: item.targetDurationMinutes.map { $0 * 60 },
                targetPaceMinPerMile: item.targetPaceMinPerMile,
                intensityLevel: item.intensityLevel,
                notes: item.notes
            )
        }

        return PlanDraft(
            name: payload.planName,
            style: payload.style,
            targetDistanceMeters: payload.targetDistanceMiles * 1609.34,
            primaryGoal: payload.primaryGoal,
            durationWeeks: payload.durationWeeks,
            daysPerWeek: payload.daysPerWeek,
            prompt: prompt,
            sessions: sessions
        )
    }

    private func fallbackDraft(
        style: String,
        profile: RunAssistantProfile,
        context: ModelContext
    ) -> PlanDraft {
        let recommendations = RunAssistantService.shared.recommendedTemplates(for: profile)
        let targetGoal = goalForStyle(style)
        let template = recommendations.first(where: { $0.primaryGoal == targetGoal })
            ?? recommendations.first
            ?? RunPlanCatalog.allTemplates.first!

        let sessions = RunAssistantService.shared.blueprintsForTemplate(
            template,
            profile: profile,
            context: context
        )

        return PlanDraft(
            name: template.name,
            style: template.style,
            targetDistanceMeters: template.targetDistanceMeters,
            primaryGoal: template.primaryGoal,
            durationWeeks: template.durationWeeks,
            daysPerWeek: profile.daysPerWeek,
            prompt: nil,
            sessions: sessions
        )
    }

    private func applyPaceGoalProgression(
        _ draft: PlanDraft,
        profile: RunAssistantProfile,
        context: ModelContext
    ) throws -> PlanDraft {
        var updated = draft
        let baseline = RunAssistantService.shared.baselinePaceMinPerMile(profile: profile, context: context)
        let goal = profile.paceGoalMinPerMile
        let totalWeeks = max(1, draft.durationWeeks)

        updated.sessions = draft.sessions.map { session in
            guard session.sessionType != "rest" else { return session }

            let progress = totalWeeks <= 1 ? 1.0 : Double(session.weekIndex) / Double(totalWeeks - 1)
            // Move toward goal over time; clamp to avoid extreme jumps.
            let projected = baseline + ((goal - baseline) * progress)

            let offset: Double
            switch session.sessionType {
            case "interval": offset = -0.40
            case "tempo": offset = -0.20
            case "easy": offset = 0.60
            case "recovery": offset = 1.00
            case "long": offset = 0.35
            default: offset = 0.0
            }

            var pace = projected + offset
            pace = min(max(pace, 5.0), 20.0)

            var updatedSession = session
            updatedSession.targetPaceMinPerMile = pace

            let volumeFactor = weeklyVolumeFactor(
                weekIndex: session.weekIndex,
                totalWeeks: totalWeeks,
                abilityLevel: profile.abilityLevel
            )
            let fraction = sessionDistanceFraction(
                sessionType: session.sessionType,
                progress: progress
            )
            let bounds = distanceBounds(
                sessionType: session.sessionType,
                targetMiles: profile.targetDistanceMiles
            )
            var targetMiles = profile.targetDistanceMiles
                * fraction
                * abilityDistanceScale(for: profile.abilityLevel)
                * volumeFactor

            if let meters = session.targetDistanceMeters, meters > 0 {
                let existingMiles = meters / 1609.34
                // Blend existing output with deterministic progression to keep some personalization.
                targetMiles = (targetMiles * 0.70) + (existingMiles * 0.30)
            }

            targetMiles = quantizedMiles(targetMiles)
            targetMiles = min(max(targetMiles, bounds.min), bounds.max)

            updatedSession.targetDistanceMeters = targetMiles * 1609.34
            updatedSession.targetDurationSeconds = targetMiles * pace * 60.0
            return updatedSession
        }
        try updated.validate()
        return updated
    }

    private struct SessionDistanceBounds {
        var min: Double
        var max: Double
    }

    private func weeklyVolumeFactor(weekIndex: Int, totalWeeks: Int, abilityLevel: String) -> Double {
        let growth: Double
        let cap: Double
        switch abilityLevel {
        case "brand_new":
            growth = 1.03
            cap = 1.30
        case "continuous":
            growth = 1.07
            cap = 1.70
        default:
            growth = 1.05
            cap = 1.50
        }

        var factor = pow(growth, Double(max(0, weekIndex)))

        let weekNumber = weekIndex + 1
        if weekNumber % 4 == 0 {
            factor *= 0.88 // Deload every fourth week.
        }
        if weekIndex == totalWeeks - 1 {
            factor *= 0.92 // Taper/test week.
        } else if weekIndex == totalWeeks - 2 {
            factor *= 0.96
        }

        return min(max(0.85, factor), cap)
    }

    private func abilityDistanceScale(for abilityLevel: String) -> Double {
        switch abilityLevel {
        case "brand_new": return 0.90
        case "continuous": return 1.10
        default: return 1.00
        }
    }

    private func sessionDistanceFraction(sessionType: String, progress: Double) -> Double {
        let clamped = min(max(progress, 0.0), 1.0)
        let (start, end): (Double, Double)
        switch sessionType {
        case "long":
            (start, end) = (0.62, 1.08)
        case "tempo":
            (start, end) = (0.42, 0.78)
        case "interval":
            (start, end) = (0.36, 0.64)
        case "recovery":
            (start, end) = (0.32, 0.58)
        default: // easy
            (start, end) = (0.40, 0.72)
        }
        return start + ((end - start) * clamped)
    }

    private func distanceBounds(sessionType: String, targetMiles: Double) -> SessionDistanceBounds {
        switch sessionType {
        case "long":
            return SessionDistanceBounds(
                min: max(0.9, targetMiles * 0.45),
                max: max(1.2, targetMiles * 1.20)
            )
        case "tempo":
            return SessionDistanceBounds(
                min: max(0.7, targetMiles * 0.35),
                max: max(1.0, targetMiles * 0.90)
            )
        case "interval":
            return SessionDistanceBounds(
                min: max(0.6, targetMiles * 0.30),
                max: max(0.9, targetMiles * 0.75)
            )
        case "recovery":
            return SessionDistanceBounds(
                min: max(0.5, targetMiles * 0.25),
                max: max(0.9, targetMiles * 0.70)
            )
        default: // easy
            return SessionDistanceBounds(
                min: max(0.7, targetMiles * 0.35),
                max: max(1.0, targetMiles * 0.85)
            )
        }
    }

    private func quantizedMiles(_ miles: Double) -> Double {
        let clamped = max(0.4, miles)
        return (clamped * 4.0).rounded() / 4.0
    }

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private func payloadFromGenerated(_ generated: AIRunPlanGeneratedPayload) -> AIRunPlanPayload {
        AIRunPlanPayload(
            planName: generated.planName,
            style: generated.style.rawValue,
            targetDistanceMiles: generated.targetDistanceMiles,
            primaryGoal: generated.primaryGoal.rawValue,
            durationWeeks: generated.durationWeeks,
            daysPerWeek: generated.daysPerWeek,
            sessions: generated.sessions.map { item in
                AIRunPlanPayload.Session(
                    weekIndex: item.weekIndex,
                    weekday: item.weekday,
                    sessionType: item.sessionType.rawValue,
                    targetDistanceMiles: item.targetDistanceMiles,
                    targetDurationMinutes: item.targetDurationMinutes,
                    targetPaceMinPerMile: item.targetPaceMinPerMile,
                    intensityLevel: item.intensityLevel.rawValue,
                    notes: item.notes
                )
            }
        )
    }
    #endif
}

private struct AIRunPlanPayload: Codable {
    struct Session: Codable {
        var weekIndex: Int
        var weekday: Int
        var sessionType: String
        var targetDistanceMiles: Double?
        var targetDurationMinutes: Double?
        var targetPaceMinPerMile: Double?
        var intensityLevel: String
        var notes: String?
    }

    var planName: String
    var style: String
    var targetDistanceMiles: Double
    var primaryGoal: String
    var durationWeeks: Int
    var daysPerWeek: Int
    var sessions: [Session]
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
private enum AIRunPlanStyle: String, Codable, Equatable {
    case speed
    case endurance
    case hybrid
    case endurance_beginner
    case endurance_intermediate
    case speed_beginner
    case speed_intermediate
}

@available(iOS 26, *)
@Generable
private enum AIRunPrimaryGoal: String, Codable, Equatable {
    case speed
    case endurance
    case hybrid
}

@available(iOS 26, *)
@Generable
private enum AIRunSessionType: String, Codable, Equatable {
    case easy
    case interval
    case tempo
    case long
    case recovery
    case rest
}

@available(iOS 26, *)
@Generable
private enum AIRunIntensityLevel: String, Codable, Equatable {
    case easy
    case moderate
    case hard
}

@available(iOS 26, *)
@Generable
private struct AIRunPlanGeneratedSession: Codable, Equatable {
    @Guide(description: "Week index from 0 to durationWeeks-1")
    var weekIndex: Int

    @Guide(description: "Weekday value from 1 to 7")
    var weekday: Int

    @Guide(description: "Session type")
    var sessionType: AIRunSessionType

    @Guide(description: "Target distance in miles. Required for easy/interval/tempo/long/recovery. Omit only for rest.")
    var targetDistanceMiles: Double?

    @Guide(description: "Target duration in minutes. Required for non-rest sessions.")
    var targetDurationMinutes: Double?

    @Guide(description: "Target pace in min/mile for non-rest sessions when possible.")
    var targetPaceMinPerMile: Double?

    @Guide(description: "Session intensity")
    var intensityLevel: AIRunIntensityLevel

    @Guide(description: "Short coaching note")
    var notes: String?
}

@available(iOS 26, *)
@Generable
private struct AIRunPlanGeneratedPayload: Codable, Equatable {
    @Guide(description: "Plan title")
    var planName: String

    @Guide(description: "Plan style")
    var style: AIRunPlanStyle

    @Guide(description: "Target distance in miles")
    var targetDistanceMiles: Double

    @Guide(description: "Primary goal")
    var primaryGoal: AIRunPrimaryGoal

    @Guide(description: "Plan duration in weeks")
    var durationWeeks: Int

    @Guide(description: "Training days per week from 1 to 7")
    var daysPerWeek: Int

    @Guide(description: "Sessions for all weeks in the plan. Every non-rest session must include distance and duration.")
    var sessions: [AIRunPlanGeneratedSession]
}
#endif
