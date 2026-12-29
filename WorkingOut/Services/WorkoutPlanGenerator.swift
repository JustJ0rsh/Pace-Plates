import Foundation
import SwiftData
import HealthKit

#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Request Model
struct WorkoutPlanRequest {
    let goal: String                // "lose" | "maintain" | "gain"
    let extraContext: String        // free-form user input
    let weightUnit: String          // "lbs" | "kg"
    let distanceUnit: String        // "mi" | "km"
    let modelContext: ModelContext  // to pull recent user data
    var mode: WorkoutPlanGenerator.Mode = .plan          // .plan => generate plan; .ask => answer Q&A
}

// NOTE: To enable on‑device Apple Intelligence / Foundation Models path, define the build setting
// `AI_FOUNDATION_AVAILABLE` for your target (Other Swift Flags -> -DAI_FOUNDATION_AVAILABLE)
// and link the appropriate SDKs when available. The code compiles safely without them.

final class WorkoutPlanGenerator {
    enum Mode { case plan, ask }

    static let shared = WorkoutPlanGenerator()
    private init() {}

    #if canImport(FoundationModels)
    // Reused session to prewarm once and reduce latency
    private var basicSession: LanguageModelSession? = nil
    #endif

    // Overlapping generations must only consume the result for their own token.
    private static let structuredPlanLock = NSLock()
    private static var structuredPlanJSONByToken: [UUID: String] = [:]

    private static func storeStructuredPlanJSON(_ json: String?, for token: UUID) {
        structuredPlanLock.lock()
        defer { structuredPlanLock.unlock() }
        // A cancelled producer can finish encoding after onTermination cleared its token.
        guard json == nil || !Task.isCancelled else { return }
        structuredPlanJSONByToken[token] = json
    }

    /// Reads and removes the structured plan JSON produced for a given request token.
    /// Call this once, after the request's stream has finished. Returns nil if the request
    /// produced no structured plan.
    static func takeStructuredPlanJSON(for token: UUID) -> String? {
        structuredPlanLock.lock()
        defer { structuredPlanLock.unlock() }
        return structuredPlanJSONByToken.removeValue(forKey: token)
    }

    #if canImport(FoundationModels)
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

    @available(iOS 26, *)
    private static func generationOptionsForAsk() -> GenerationOptions {
        generationOptions(
            sampling: .random(probabilityThreshold: 0.96),
            temperature: 0.9
        )
    }

    @available(iOS 26, *)
    private static func generationOptionsForPlan() -> GenerationOptions {
        generationOptions(
            sampling: .random(probabilityThreshold: 0.9),
            temperature: 0.55
        )
    }

    #endif


    func persistenceModelIdentifier() -> String {
        AIProviderManager.appleIntelligenceModelIdentifier
    }

    // Prewarm on AI tab open to reduce first-token latency
    @MainActor
    func prewarmIfPossible() async {
        guard !AppLaunchConfiguration.current.isUITest else {
            return
        }

        guard AIProviderManager.currentStatus().canGenerateNow else {
            return
        }

        #if AI_FOUNDATION_AVAILABLE
        if #available(iOS 26, *) {
            #if canImport(FoundationModels)
            if basicSession == nil {
                basicSession = LanguageModelSession(
                    instructions: "You are a friendly, creative fitness and nutrition coach. Provide practical guidance with a bit of variety and fresh ideas."
                )
                basicSession?.prewarm()
            }
            #endif
        }
        #endif
    }

    
    /// Reset/offload the model sessions to clear context and free memory
    @MainActor
    func resetModelContext() {
        #if AI_FOUNDATION_AVAILABLE
        if #available(iOS 26, *) {
            #if canImport(FoundationModels)
            basicSession = nil
            #endif
        }
        #endif
    }
    
    /// Summarize a conversation for continuity when context resets
    static func summarizeConversation(_ messages: [(String, String)]) async -> String? {
        #if AI_FOUNDATION_AVAILABLE
        if #available(iOS 26, *) {
            #if canImport(FoundationModels)
            let recentMessages = messages.suffix(8)
            guard !recentMessages.isEmpty else { return nil }

            // Keep the deterministic handoff below conversationContext's cap.
            // Prefer the newest turns while preserving their display order.
            let heading = "Previous conversation summary:"
            let maxSummaryChars = 320
            var selected: [String] = []
            var usedChars = heading.count

            for (role, text) in recentMessages.reversed() {
                let cleaned = normalizedConversationText(text)
                guard !cleaned.isEmpty else { continue }

                let available = maxSummaryChars - usedChars - 1
                guard available > role.count + 3 else { break }
                let previewLimit = min(120, available - role.count - 2)
                let preview = String(cleaned.prefix(previewLimit))
                selected.insert("\(role): \(preview)", at: 0)
                usedChars += role.count + preview.count + 3
            }

            guard !selected.isEmpty else { return nil }
            return ([heading] + selected).joined(separator: "\n")
            #endif
        }
        #endif
        return nil
    }

    /// Retrieve the structured plan with this token after the stream finishes.
    func generatePlanStream(request: WorkoutPlanRequest,
                            token: UUID) -> AsyncThrowingStream<String, Error> {
        if request.mode == .ask {
            return generateAskStream(request: request, history: [])
        }
        Self.storeStructuredPlanJSON(nil, for: token)

        let status = AIProviderManager.currentStatus()
        guard status.canGenerateNow else {
            return unavailableStream(message: status.unavailableDescription)
        }
        return generatePlanStreamOnDevice(request: request, token: token)
    }

    // Streaming for Ask mode with concise conversation context (no repetition)
    func generateAskStream(request: WorkoutPlanRequest,
                           history: [(String, String)],
                           summary: String? = nil) -> AsyncThrowingStream<String, Error> {
        if AppLaunchConfiguration.current.isUITest {
            return AsyncThrowingStream { continuation in
                continuation.yield("Keep an easy run conversational and controlled. Slow down whenever breathing becomes strained.")
                continuation.finish()
            }
        }

        let status = AIProviderManager.currentStatus()
        let conversationContext = Self.conversationContext(
            for: request.extraContext,
            history: history,
            summary: summary
        )
        guard status.canGenerateNow else {
            return unavailableStream(message: status.unavailableDescription)
        }

        #if AI_FOUNDATION_AVAILABLE && canImport(FoundationModels)
        return AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    try Task.checkCancellation()
                    let generationOptions = Self.generationOptionsForAsk()
                    // Use a fresh, ephemeral session to avoid context accumulation
                    let session: LanguageModelSession = await MainActor.run {
                        LanguageModelSession(
                            instructions: "You are a concise fitness/nutrition coach. Keep answers short, safe, and practical."
                        )
                    }

                    let userStats = await Self.collectRecentStats(
                        context: request.modelContext,
                        weightUnit: request.weightUnit,
                        distanceUnit: request.distanceUnit,
                        mode: .ask
                    )

                    let equipment = UserDefaults.standard.string(forKey: "userEquipment")
                    let prompt = AIPromptBuilder.buildConversationPrompt(
                        goal: request.goal,
                        question: request.extraContext,
                        weightUnit: request.weightUnit,
                        distanceUnit: request.distanceUnit,
                        userStats: userStats,
                        equipment: equipment,
                        conversationContext: conversationContext,
                        maxChars: 900
                    )

                    var emittedText = ""
                    for try await snapshot in session.streamResponse(
                        to: AIPromptBuilder.clamp(prompt),
                        options: generationOptions
                    ) {
                        if Task.isCancelled { break }
                        let currentText = snapshot.content
                            .replacingOccurrences(of: "\r\n", with: "\n")
                            .replacingOccurrences(of: "\r", with: "\n")

                        let delta = AIStreamSmoothing.appendableDelta(
                            previous: emittedText,
                            current: currentText
                        )

                        guard !delta.isEmpty else { continue }
                        emittedText += delta
                        for piece in AIStreamSmoothing.wordChunked(delta, maxChunkChars: 34) {
                            continuation.yield(piece)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable termination in
                if case .cancelled = termination {
                    producer.cancel()
                }
            }
        }
        #else
        return unavailableStream(message: "AI is currently unavailable. Please try again later.")
        #endif
    }

    private func unavailableStream(message: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(message)
            continuation.finish()
        }
    }


    private static func conversationContext(
        for currentQuestion: String,
        history: [(String, String)],
        summary: String?,
        maxChars: Int = 420
    ) -> String? {
        let normalizedQuestion = normalizedConversationText(currentQuestion)
        var recentTurns = history.compactMap { role, text -> (String, String)? in
            let cleaned = normalizedConversationText(text)
            guard !cleaned.isEmpty else { return nil }

            let lower = cleaned.lowercased()
            guard lower != "generating..."
                && lower != "generating…"
                && lower != "no response generated. please try again."
                && lower != "unable to generate response. please try again." else {
                return nil
            }

            return (role, cleaned)
        }

        if let lastTurn = recentTurns.last,
           lastTurn.0.lowercased().contains("user"),
           normalizedConversationText(lastTurn.1) == normalizedQuestion {
            recentTurns.removeLast()
        }

        var lines: [String] = []
        if let summary = summary?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            lines.append("Summary: \(summary)")
        }

        for (role, text) in recentTurns.suffix(4) {
            let preview = String(text.prefix(160))
            lines.append("\(role): \(preview)")
        }

        guard !lines.isEmpty else { return nil }

        var assembled: [String] = []
        var totalChars = 0
        for line in lines {
            let separatorCount = totalChars == 0 ? 0 : 1
            let available = maxChars - totalChars - separatorCount
            guard available > 0 else { break }
            let clipped = String(line.prefix(available))
            guard !clipped.isEmpty else { continue }
            assembled.append(clipped)
            totalChars += clipped.count + separatorCount
        }

        guard !assembled.isEmpty else { return nil }
        return assembled.joined(separator: "\n")
    }

    private static func normalizedConversationText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: On‑device (Apple Intelligence)
    private func generatePlanStreamOnDevice(request: WorkoutPlanRequest,
                                            token: UUID) -> AsyncThrowingStream<String, Error> {
        #if AI_FOUNDATION_AVAILABLE && canImport(FoundationModels)
        return AsyncThrowingStream { continuation in
            let producer = Task {
                let session = await MainActor.run {
                    LanguageModelSession(
                        instructions: "You are a friendly, creative fitness/nutrition coach. Keep answers short, varied, and actionable."
                    )
                }
                let userStats = await Self.collectRecentStats(
                    context: request.modelContext,
                    weightUnit: request.weightUnit,
                    distanceUnit: request.distanceUnit,
                    mode: .plan
                )
                let generated = await Self.streamStructuredPlanMarkdown(
                    session: session,
                    request: request,
                    userStats: userStats,
                    continuation: continuation,
                    token: token
                )
                if !generated && !Task.isCancelled {
                    continuation.yield("⚠️ **Generation Failed**\n\nUnable to generate a structured plan right now. Please try again.")
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable termination in
                if case .cancelled = termination {
                    producer.cancel()
                    _ = Self.takeStructuredPlanJSON(for: token)
                }
            }
        }
        #else
        return unavailableStream(message: "AI is currently unavailable. Please try again later.")
        #endif
    }

    // MARK: - Stats Aggregation
    struct UserStats {
        // Strength
        let workoutSessions: Int
        let totalLifted: Double
        // Running (last 14d)
        let runSessions: Int
        let totalDistance: Double
        // Running (this week)
        let weeklyRunSessions: Int
        let weeklyDistance: Double
        // Typical distance and suggested long run
        let typicalRunDistance: Double?
        let suggestedLongRunDistance: Double?
        // Weight + units
        let latestWeight: Double?
        let weightUnit: String
        let distanceUnit: String
        // Library and baselines
        let exerciseBaselines: [ExerciseBaseline]
        let exerciseLibrary: [String]
        // HealthKit data
        let todaySteps: Int?
        let recentHealthKitRuns: Int
        let avgRecentPace: String?
        // User profile
        let experienceLevel: String  // "beginner" or "experienced"
    }
    
    @MainActor
    private static func collectRecentStats(
        context: ModelContext,
        weightUnit: String,
        distanceUnit: String,
        mode: Mode
    ) async -> UserStats {
        // Last 14 days
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -14, to: Date()) ?? Date()
        // This week (locale-aware)
        let startOfWeek: Date = {
            let comps = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: Date())
            return calendar.date(from: comps) ?? calendar.startOfDay(for: Date())
        }()

        // Load only the days the prompt uses. Every run can carry its whole route.
        var runQuery = FetchDescriptor<RunningSession>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        var weightQuery = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        var workoutQuery = FetchDescriptor<WorkoutSession>()
        // While edits are unsaved, a bounded read can order equal dates differently from a full one.
        if mode == .ask || !context.hasChanges {
            let runStart = mode == .plan ? min(start, startOfWeek) : start
            runQuery.predicate = #Predicate { $0.date >= runStart }
            weightQuery.fetchLimit = 1
            workoutQuery.predicate = #Predicate { $0.date >= start }
        }
        let workouts = mode == .plan ? (try? context.fetch(workoutQuery)) ?? [] : []
        let now = Date()
        let runs = ((try? context.fetch(runQuery)) ?? []).filter { $0.isRunningActivity && $0.date <= now }
        let exerciseDefs = mode == .plan ? (try? context.fetch(FetchDescriptor<ExerciseDefinition>())) ?? [] : []
        var weights = (try? context.fetch(weightQuery)) ?? []
        if mode == .plan, weights.isEmpty {
            // SwiftData leaves out an unreadable entry, which may have been the one asked for.
            weightQuery.fetchLimit = nil
            weights = (try? context.fetch(weightQuery)) ?? []
        }

        let recentWorkouts = workouts.filter { $0.date >= start }
        let recentRuns = mode == .plan ? runs.filter { $0.date >= start } : runs

        // Volume = sum(reps * weight) across logs
        var totalLifted: Double = 0
        for session in recentWorkouts {
            for log in session.exerciseLogs ?? [] where ExerciseRecommendationService.isCompletedPositiveStrengthSet(log) {
                let weight = UnitConverter.weight(log.weight, from: log.weightUnit, to: weightUnit)
                totalLifted += Double(log.effectiveReps) * weight
            }
        }

        // Distance in desired unit
        var totalDistance: Double = 0
        var weeklyDistance: Double = 0
        var weeklyRunCount = 0
        // For distance-weighted average pace
        var aggDurationSec14d: TimeInterval = 0
        var aggDistanceUnits14d: Double = 0
        var recentDistances: [Double] = []
        
        for run in recentRuns {
            let normalized = UnitConverter.runDistance(run.distance, unit: run.distanceUnit)
            guard normalized.unit == "km" || normalized.unit == "mi" else { continue }
            let converted = UnitConverter.distance(normalized.value, from: normalized.unit, to: distanceUnit)
            guard converted.isFinite, converted >= 0 else { continue }
            totalDistance += converted
            if mode == .plan && run.date >= startOfWeek {
                weeklyDistance += converted
                weeklyRunCount += 1
            }
            if converted > 0, run.duration.isFinite, run.duration > 0 {
                aggDurationSec14d += run.duration
                aggDistanceUnits14d += converted
            }
            if converted > 0 { recentDistances.append(converted) }
        }

        let latestWeight = weights.first.map { UnitConverter.weight($0.weight, from: $0.weightUnit, to: weightUnit) }

        let baselines = mode == .plan
            ? ExerciseRecommendationService.baselines(context: context, preferredUnit: weightUnit)
            : []
        
        // Fetch HealthKit data asynchronously
        var todaySteps: Int? = nil
        var recentHealthKitRuns = 0
        var avgRecentPace: String? = nil
        
        func paceText(seconds: TimeInterval, distance: Double) -> String? {
            guard distance > 0, let total = Int(exactly: (seconds / distance).rounded()), total >= 0 else { return nil }
            return String(format: "%lld:%02lld per %@", total / 60, total % 60, distanceUnit)
        }

        if mode == .plan || aggDistanceUnits14d <= 0, HKHealthStore.isHealthDataAvailable() {
            let hkManager = HealthKitManager.shared
            if mode == .plan {
                todaySteps = try? await hkManager.todayStepCount()
            }
            if let hkWorkouts = try? await hkManager.fetchRecentRuns(limit: 10, runningOnly: true) {
                let recent = hkWorkouts.filter { $0.endDate >= start && $0.endDate <= now }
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
                        let distanceInUnit = UnitConverter.distance(distanceM, from: "m", to: distanceUnit)
                        hkTotalDuration += duration
                        hkTotalDistanceUnits += distanceInUnit
                    }
                    avgRecentPace = paceText(seconds: hkTotalDuration, distance: hkTotalDistanceUnits)
                }
            }
        }

        if aggDistanceUnits14d > 0 {
            avgRecentPace = paceText(seconds: aggDurationSec14d, distance: aggDistanceUnits14d)
        }

        // Compute typical distance (median of last up to 6 runs)
        var typicalRunDistance: Double? = nil
        var suggestedLongRun: Double? = nil
        let sorted = recentDistances.prefix(6).sorted()
        if !sorted.isEmpty {
            let mid = sorted.count / 2
            let median = sorted.count % 2 == 0 ? (sorted[mid-1] + sorted[mid]) / 2.0 : sorted[mid]
            let base = roundRunDistance(median, unit: distanceUnit)
            typicalRunDistance = base
            let minStep = distanceUnit.lowercased().contains("km") ? 1.0 : 0.5
            suggestedLongRun = roundRunDistance(base + max(base * 0.15, minStep), unit: distanceUnit)
        }

        // Get experience level from UserDefaults
        let experienceLevel = UserDefaults.standard.string(forKey: "experienceLevel") ?? "beginner"
        
        return UserStats(
            workoutSessions: recentWorkouts.count,
            totalLifted: totalLifted,
            runSessions: recentRuns.count,
            totalDistance: totalDistance,
            weeklyRunSessions: weeklyRunCount,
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


    // MARK: - Structured plan generation helpers
    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private static func streamStructuredPlanMarkdown(
        session: LanguageModelSession,
        request: WorkoutPlanRequest,
        userStats: UserStats,
        continuation: AsyncThrowingStream<String, Error>.Continuation,
        token: UUID
    ) async -> Bool {
        let prompt = AIPromptBuilder.buildPlanPrompt(
            goal: request.goal,
            context: request.extraContext,
            weightUnit: request.weightUnit,
            distanceUnit: request.distanceUnit,
            userStats: userStats
        )

        do {
            var previousPreviewText = ""
            var emittedText = ""
            var finalRawContent: GeneratedContent? = nil

            let stream = session.streamResponse(
                to: prompt,
                generating: WorkoutPlan.self,
                options: Self.generationOptionsForPlan()
            )

            for try await snapshot in stream {
                if Task.isCancelled { return false }

                finalRawContent = snapshot.rawContent
                let preview = partialMarkdownPreview(
                    from: snapshot.rawContent,
                    fallback: previousPreviewText,
                    distanceUnit: request.distanceUnit
                )
                let delta = AIStreamSmoothing.appendableDelta(previous: emittedText, current: preview)
                previousPreviewText = preview

                guard !delta.isEmpty else { continue }
                for piece in AIStreamSmoothing.wordChunked(delta, maxChunkChars: 52) {
                    emittedText += piece
                    continuation.yield(piece)
                }
            }

            guard let finalRawContent else { return false }
            let finalPlan = try WorkoutPlan(finalRawContent)
            guard finalPlan.weeks.count == 1, finalPlan.weeks.first?.days.count == 7 else { return false }
            let normalizedPlan = normalizePlan(finalPlan)
            Self.storeStructuredPlanJSON(Self.encodeStructuredPlanJSON(normalizedPlan), for: token)

            let finalMarkdown = formatMarkdown(from: normalizedPlan)
            let finalDelta = AIStreamSmoothing.appendableDelta(previous: emittedText, current: finalMarkdown)
            if !finalDelta.isEmpty {
                for piece in AIStreamSmoothing.wordChunked(finalDelta, maxChunkChars: 52) {
                    continuation.yield(piece)
                }
            } else if emittedText.isEmpty && !finalMarkdown.isEmpty {
                continuation.yield(finalMarkdown)
            }
            return true
        } catch {
            print("⚠️ Guided generation fallback to text stream: \(error.localizedDescription)")
            return false
        }
    }

    static func markdownFromStructuredPlanJSON(_ json: String) -> String? {
        guard let plan = try? JSONDecoder().decode(WorkoutPlan.self, from: Data(json.utf8)) else { return nil }
        return formatMarkdown(from: normalizePlan(plan))
    }

    private static func encodeStructuredPlanJSON(_ plan: WorkoutPlan) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(plan) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func formatMarkdown(from plan: WorkoutPlan) -> String {
        var out: [String] = []
        out.append("## This Week's Training Plan")
        out.append("")
        if !plan.overview.isEmpty { out.append(plan.overview); out.append("") }

        // Use only first week for weekly view
        if let week = plan.weeks.first {
            for day in week.days {
                out.append("### \(day.title)")
                if day.items.isEmpty {
                    // Rest or recovery indicator
                    switch day.type {
                    case .activeRecovery: out.append("- Active Recovery")
                    case .rest: out.append("- Rest Day")
                    default: break
                    }
                } else {
                    for item in day.items {
                        if let sets = item.sets, let reps = item.reps {
                            // Strength item; include suggested weight if present
                            if let w = item.suggestedWeight, !w.isEmpty {
                                out.append("- **\(item.name)** — \(sets)x\(reps) @ \(w)")
                            } else {
                                out.append("- **\(item.name)** — \(sets)x\(reps)")
                            }
                        } else if let dist = item.distance, let unit = item.distanceUnit {
                            var line = "- \(item.name): \(String(format: "%.1f", dist)) \(unit)"
                            if let pace = item.pace { line += " @ \(pace)" }
                            if let mins = item.durationMinutes { line += " (\(mins) min)" }
                            if let eff = item.effort, !eff.isEmpty { line += " — \(eff)" }
                            out.append(line)
                        } else {
                            // Generic item with optional notes
                            var line = "- \(item.name)"
                            if let n = item.notes, !n.isEmpty { line += ": \(n)" }
                            out.append(line)
                        }
                    }
                }
                out.append("")
            }
        }

        if !plan.guidance.isEmpty {
            out.append("---")
            out.append(plan.guidance)
        }
        return out.joined(separator: "\n")
    }

    private static func partialMarkdownPreview(from rawContent: GeneratedContent,
                                               fallback: String,
                                               distanceUnit: String) -> String {
        guard let data = rawContent.jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return fallback
        }

        var out: [String] = ["## This Week's Training Plan", ""]

        let overview = PlanPreviewValue.string(root["overview"])
        if !overview.isEmpty {
            out.append(overview)
            out.append("")
        }

        if let weeks = root["weeks"] as? [Any],
           let firstWeek = weeks.first as? [String: Any],
           let days = firstWeek["days"] as? [Any] {
            for dayValue in days {
                guard let day = dayValue as? [String: Any] else { continue }
                let dayTitle = PlanPreviewValue.string(day["title"])
                guard !dayTitle.isEmpty else { continue }

                out.append("### \(dayTitle)")

                var emittedItems = false
                if let items = day["items"] as? [Any] {
                    for itemValue in items {
                        guard let item = itemValue as? [String: Any],
                              let line = previewLine(from: item, distanceUnit: distanceUnit) else { continue }
                        out.append(line)
                        emittedItems = true
                    }
                }

                if !emittedItems {
                    let dayType = PlanPreviewValue.string(day["type"]).lowercased()
                    if dayType == DayType.activeRecovery.rawValue.lowercased() {
                        out.append("- Active Recovery")
                    } else if dayType == DayType.rest.rawValue.lowercased() {
                        out.append("- Rest Day")
                    }
                }

                out.append("")
            }
        }

        let guidance = PlanPreviewValue.string(root["guidance"])
        if !guidance.isEmpty {
            out.append("---")
            out.append(guidance)
        }

        let rendered = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rendered.isEmpty ? fallback : rendered
    }

    private static func previewLine(from item: [String: Any], distanceUnit: String) -> String? {
        let name = PlanPreviewValue.string(item["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        if let sets = PlanPreviewValue.int(item["sets"]), let reps = PlanPreviewValue.int(item["reps"]) {
            let suggestedWeight = PlanPreviewValue.string(item["suggestedWeight"])
            if !suggestedWeight.isEmpty {
                return "- **\(name)** — \(sets)x\(reps) @ \(suggestedWeight)"
            }
            return "- **\(name)** — \(sets)x\(reps)"
        }

        if let distance = PlanPreviewValue.double(item["distance"]) {
            let unit = {
                let found = PlanPreviewValue.string(item["distanceUnit"])
                return found.isEmpty ? distanceUnit : found
            }()
            var line = "- \(name): \(String(format: "%.1f", distance)) \(unit)"
            let pace = PlanPreviewValue.string(item["pace"])
            if !pace.isEmpty { line += " @ \(pace)" }
            if let minutes = PlanPreviewValue.int(item["durationMinutes"]) { line += " (\(minutes) min)" }
            let effort = PlanPreviewValue.string(item["effort"])
            if !effort.isEmpty { line += " — \(effort)" }
            return line
        }

        let notes = PlanPreviewValue.string(item["notes"])
        if !notes.isEmpty {
            return "- \(name): \(notes)"
        }
        return "- \(name)"
    }

    private static func normalizePlan(_ plan: WorkoutPlan, calendar: Calendar = .current) -> WorkoutPlan {
        let normalizedWeek = normalizeWeek(plan.weeks.first, calendar: calendar)
        return WorkoutPlan(
            title: plan.title,
            overview: plan.overview,
            unit: plan.unit,
            weeks: [normalizedWeek],
            guidance: plan.guidance
        )
    }

    private static func normalizeWeek(_ week: Week?, calendar: Calendar) -> Week {
        let orderedWeekdays = localeWeekdayOrder(calendar: calendar)
        let sourceDays = week?.days ?? []
        var buckets: [Int: Day] = [:]

        for (offset, day) in sourceDays.enumerated() {
            let weekday = weekdayIndex(from: day.title, calendar: calendar)
                ?? orderedWeekdays[offset % orderedWeekdays.count]
            let normalized = Day(
                title: weekdayLabel(for: weekday, calendar: calendar),
                type: day.type,
                items: deduplicatedItems(day.items)
            )

            if let existing = buckets[weekday] {
                buckets[weekday] = mergeDays(existing, normalized)
            } else {
                buckets[weekday] = normalized
            }
        }

        let normalizedDays: [Day] = orderedWeekdays.map { weekday in
            buckets[weekday] ?? Day(
                title: weekdayLabel(for: weekday, calendar: calendar),
                type: .rest,
                items: []
            )
        }

        let title = week?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Week(
            title: title?.isEmpty == false ? title! : "Week 1",
            days: normalizedDays
        )
    }

    private static func mergeDays(_ primary: Day, _ secondary: Day) -> Day {
        let mergedItems = deduplicatedItems(primary.items + secondary.items)
        let trainingType = [primary.type, secondary.type].first { $0 != .rest && $0 != .activeRecovery }
        let type = trainingType ?? (mergedItems.isEmpty ? primary.type : .fullBodyStrength)
        return Day(title: primary.title, type: type, items: mergedItems)
    }

    private static func deduplicatedItems(_ items: [Item]) -> [Item] {
        var seen: Set<String> = []
        var result: [Item] = []
        for item in items {
            let key = itemDedupKey(item)
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }

    private static func itemDedupKey(_ item: Item) -> String {
        let name = normalizedToken(item.name)
        let sets = item.sets.map(String.init) ?? ""
        let reps = item.reps.map(String.init) ?? ""
        let weight = normalizedToken(item.suggestedWeight ?? "")
        let distance = item.distance.map { String(format: "%.2f", $0) } ?? ""
        let unit = normalizedToken(item.distanceUnit ?? "")
        let pace = normalizedToken(item.pace ?? "")
        let duration = item.durationMinutes.map(String.init) ?? ""
        let effort = normalizedToken(item.effort ?? "")
        return "\(name)|\(sets)|\(reps)|\(weight)|\(distance)|\(unit)|\(pace)|\(duration)|\(effort)"
    }

    private static func normalizedToken(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func localeWeekdayOrder(calendar: Calendar) -> [Int] {
        let firstWeekday = calendar.firstWeekday
        return (0..<7).map { ((firstWeekday - 1 + $0) % 7) + 1 }
    }

    private static func weekdayLabel(for weekday: Int, calendar: Calendar) -> String {
        let symbols = calendar.shortWeekdaySymbols
        let index = max(0, min(6, weekday - 1))
        return symbols.indices.contains(index) ? symbols[index] : "Day \(weekday)"
    }

    private static func weekdayIndex(from title: String, calendar: Calendar) -> Int? {
        let lowered = title.lowercased()
        let normalized = lowered.replacingOccurrences(of: "[^a-z]", with: " ", options: .regularExpression)
        let tokens = Set(normalized.split(separator: " ").map(String.init))

        for idx in 0..<7 {
            let full = normalizedDayToken(calendar.weekdaySymbols[idx])
            let short = normalizedDayToken(calendar.shortWeekdaySymbols[idx])
            if tokens.contains(full) || tokens.contains(short) {
                return idx + 1
            }
        }

        let fallback: [(String, Int)] = [
            ("sun", 1), ("sunday", 1),
            ("mon", 2), ("monday", 2),
            ("tue", 3), ("tues", 3), ("tuesday", 3),
            ("wed", 4), ("wednesday", 4),
            ("thu", 5), ("thur", 5), ("thurs", 5), ("thursday", 5),
            ("fri", 6), ("friday", 6),
            ("sat", 7), ("saturday", 7)
        ]
        for (token, weekday) in fallback where tokens.contains(token) {
            return weekday
        }
        return nil
    }

    private static func normalizedDayToken(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "[^a-z]", with: "", options: .regularExpression)
    }
    #endif
}

enum PlanPreviewValue {
    static func string(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String, let int = Int(string) { return int }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String, let double = Double(string) { return double }
        return nil
    }
}
