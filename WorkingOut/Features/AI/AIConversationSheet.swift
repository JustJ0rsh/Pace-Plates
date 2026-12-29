import SwiftUI
import SwiftData

struct AIConversationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let request: WorkoutPlanRequest

    @State private var content: String = ""
    @State private var isStreaming: Bool = true
    @State private var finishedResponse = false
    private var canUseResponse: Bool {
        finishedResponse && !isStreaming && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && structuredPlanJSON != nil
    }
    @State private var errorText: String? = nil
    @State private var showShare: Bool = false
    @State private var showSaved: Bool = false
    @State private var streamTask: Task<Void, Never>? = nil
    @State private var streamingOpacity: Double = 0.5
    @State private var showScheduleOptions = false
    @State private var cachedBaselinePaceMinPerUnit: Double? = nil
    @State private var structuredPlanJSON: String? = nil
    @AppStorage("useStructuredPlanView") private var useStructuredPlanView: Bool = false
    @State private var scroll = AIStreamScroll()
    @State private var showTemplateSuccess = false
    @State private var coachDraft: CoachLegacyDraftRequest?
    @State private var createdTemplatesCount = 0
    @State private var waitingForFirstChunk = true
    @State private var conversationID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if isStreaming && waitingForFirstChunk {
                            preStreamLoadingContent
                        } else {
                            response
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .fill(AppTheme.secondaryBackgroundColor.opacity(0.92))
                                )
                                .id("streamText")
                                .opacity(isStreaming ? streamingOpacity : 1.0)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
                    .streamContent($scroll)
                }
                .streamViewport($scroll, isStreaming: $isStreaming)
                .onChange(of: content) { _, _ in
                    if isStreaming && scroll.autoFollow {
                        withAnimation(reduceMotion ? nil : .linear(duration: 0.12)) {
                            proxy.scrollTo("streamText", anchor: .bottom)
                        }
                    }
                }
            }
            .navigationTitle("Weekly Training Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button { save() } label: { Image(systemName: "tray.and.arrow.down") }
                        .accessibilityLabel("Save")
                        .disabled(!canUseResponse)
                }

            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomActionBar }
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
            .appBackground(AppTheme.gradientRuns)
            .foregroundColor(AppTheme.textColor)
            // Do not block scrolling: observe drag simultaneously
            .simultaneousGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { _ in
                        if isStreaming {
                            scroll.userIsDragging = true
                            scroll.autoFollow = false
                        }
                    }
                    .onEnded { _ in
                        // Small delay to avoid flicker, then re-evaluate pinned
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            scroll.userIsDragging = false
                            if isStreaming { scroll.autoFollow = scroll.isPinnedToBottom }
                        }
                }
            )
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [content])
        }
        .sheet(item: $coachDraft) { draft in
            NavigationStack {
                CoachPlanBuilderView(document: draft.document)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { coachDraft = nil } } }
            }
        }
        .modifier(PlanSchedule(isPresented: $showScheduleOptions, canSchedule: canUseResponse,
                               loadingStyle: .secondary, conversation: makeConversation))
        .alert("Plan Ready", isPresented: $showTemplateSuccess) {
            Button("OK") { }
        } message: {
            Text("Coach activated this plan and created \(createdTemplatesCount) executable session\(createdTemplatesCount == 1 ? "" : "s").")
        }
        .task { 
            // Pre-compute a baseline pace from recent local runs for sanity checks
            cachedBaselinePaceMinPerUnit = computeBaselinePaceMinutes()
            streamTask = Task { await stream() }
        }
        .onDisappear {
            // Cancel any ongoing streaming when the view disappears
            streamTask?.cancel()
            streamTask = nil
            isStreaming = false
            waitingForFirstChunk = false
        }
        .alert("Error", isPresented: .constant(errorText != nil)) {
            Button("OK", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
        .alert("Saved", isPresented: $showSaved) {
            Button("OK", role: .cancel) { showSaved = false }
        } message: { Text("Conversation saved") }
    }

    @ViewBuilder
    private var response: some View {
        #if canImport(FoundationModels)
        if let json = structuredPlanJSON, useStructuredPlanView, let cards = try? StructuredPlanCards(json: json) {
            cards
        } else {
            MarkdownView(text: displayText)
        }
        #else
        MarkdownView(text: displayText)
        #endif
    }

    private var displayText: String {
        content.isEmpty && !isStreaming ? "No response generated. Please try again." : content
    }

    @ViewBuilder
    private var preStreamLoadingContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom) {
                Spacer(minLength: 40)
                loadingBubble(text: loadingPromptText, isAssistant: false, isGeneratingBubble: false)
            }

            HStack(alignment: .bottom) {
                loadingBubble(text: "Generating…", isAssistant: true, isGeneratingBubble: true)
                    .id("streamText")
                Spacer(minLength: 40)
            }
        }
    }

    private var loadingPromptText: String {
        let trimmed = request.extraContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return "Create a weekly training plan for my \(request.goal) goal."
    }

    @ViewBuilder
    private func loadingBubble(text: String, isAssistant: Bool, isGeneratingBubble: Bool) -> some View {
        let bubbleFill: Color = isAssistant
            ? AppTheme.secondaryBackgroundColor.opacity(0.90)
            : AppTheme.accentColor.opacity(0.22)

        VStack(alignment: .leading, spacing: 0) {
            if isGeneratingBubble {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: AppTheme.textColor))
                        .scaleEffect(0.85)
                    Text(text)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textColor)
                }
                .padding(14)
            } else {
                MarkdownView(text: text)
                    .padding(14)
            }
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(bubbleFill)

                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(AppTheme.textColor.opacity(0.12), lineWidth: 1)
            }
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)
        .opacity(isAssistant && isGeneratingBubble ? streamingOpacity : 1.0)
    }
    
    private func stream() async {
        do {
            // Start clear and gradually become visible
            await MainActor.run {
                isStreaming = true
                finishedResponse = false
                structuredPlanJSON = nil
                streamingOpacity = 0.2
                content = ""
                waitingForFirstChunk = true
                scroll.autoFollow = true
                withAnimation(.easeInOut(duration: 0.25)) {
                    streamingOpacity = 1.0
                }
            }

            // Per-request token so overlapping generations never read each other's plan JSON.
            let requestToken = UUID()
            // Drain the token's entry even if the stream throws below; the normal-path
            // read removes it first, making this a no-op on success.
            defer { _ = WorkoutPlanGenerator.takeStructuredPlanJSON(for: requestToken) }

            for try await chunk in WorkoutPlanGenerator.shared.generatePlanStream(request: request, token: requestToken) {
                // Check for cancellation
                if Task.isCancelled { break }
                
                await MainActor.run {
                    if waitingForFirstChunk && !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        waitingForFirstChunk = false
                    }
                    content += chunk
                }
            }

            try Task.checkCancellation()
            // Read (and remove) only this request's structured plan JSON.
            let producedPlanJSON = WorkoutPlanGenerator.takeStructuredPlanJSON(for: requestToken)

            await MainActor.run {
                structuredPlanJSON = producedPlanJSON

                var finalized = content
                #if canImport(FoundationModels)
                if let structuredPlanJSON, let markdown = WorkoutPlanGenerator.markdownFromStructuredPlanJSON(structuredPlanJSON) {
                    finalized = markdown
                }
                #endif
                content = fillPlaceholdersIfNeeded(in: sanitize(finalized))
                finishedResponse = true
            }
        } catch is CancellationError {
            // Silently handle cancellation
        } catch {
            await MainActor.run { errorText = error.localizedDescription }
        }
        await MainActor.run {
            isStreaming = false
            waitingForFirstChunk = false
            streamingOpacity = 1.0
            streamTask = nil
            scroll.autoFollow = false
        }
    }

    private func fillPlaceholdersIfNeeded(in full: String) -> String {
        // Replace lines like "- Day 1: ..." with simple, data-informed suggestions
        func isPlaceholder(_ line: String) -> Bool {
            let t = line.trimmingCharacters(in: .whitespaces)
            // Match bullets starting with '-' or '•'
            return (t.hasPrefix("- Day ") || t.hasPrefix("• Day ")) && t.contains("...")
        }
        let lines = full.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        // Baselines read every saved set, so skip them when there is nothing to fill in.
        guard lines.contains(where: isPlaceholder) else { return full }

        let baselines = ExerciseRecommendationService.baselines(context: request.modelContext, preferredUnit: request.weightUnit)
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
            let sa = la[6].map { "**\(a.name)** — 4x6 @ \($0.formatted(.number.grouping(.never).precision(.fractionLength(0...1)))) \(unit)" } ?? "**\(a.name)** — 4x6"
            let sb = lb[8].map { "**\(b.name)** — 4x8 @ \($0.formatted(.number.grouping(.never).precision(.fractionLength(0...1)))) \(unit)" } ?? "**\(b.name)** — 4x8"
            let sc = lc[10].map { "**\(c.name)** — 3x10 @ \($0.formatted(.number.grouping(.never).precision(.fractionLength(0...1)))) \(unit)" } ?? "**\(c.name)** — 3x10"
            return "\(sa); \(sb); \(sc)"
        }

        let mapped = lines.map { isPlaceholder($0) ? $0.replacingOccurrences(of: "...", with: trio()) : $0 }
        return mapped.joined(separator: "\n")
    }

    private func sanitize(_ full: String) -> String {
        // Filter out obvious system/instruction lines but accept content by default
        let rawLines = full.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var out: [String] = []
        var started = false
        var skippingContext = false
        
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()

            // Start accepting content when we see common heading patterns OR any substantive content
            if !started {
                // Obvious system/instruction lines to skip at the beginning
                if lower.hasPrefix("you are") || 
                   lower.hasPrefix("generate") ||
                   lower.hasPrefix("create a") && lower.contains("training plan") && line == full.components(separatedBy: "\n").first ||
                   lower.hasPrefix("output format:") ||
                   lower.hasPrefix("instructions:") {
                    continue
                }
                
                // Accept content when we see headings OR substantive text (more than 10 chars and not a system message)
                if lower.hasPrefix("#") || // Any markdown heading
                   lower.hasPrefix("**day ") || // Bold day markers
                   lower.hasPrefix("day ") ||
                   lower.contains("training plan") ||
                   lower.contains("workout") ||
                   lower.contains("week ") ||
                   (trimmed.count > 10 && !lower.contains("format") && !lower.contains("instruction")) {
                    started = true
                }
                
                // If we haven't started yet, skip this line
                if !started { continue }
            }

            // Skip any lines that echo prompt scaffolding (even after started)
            if lower.hasPrefix("notes:") && lower.count < 20 { continue }
            if lower.contains("output format strictly") { continue }
            if lower.hasPrefix("output format") { continue }

            // Skip baselines echo block
            if lower.hasPrefix("recent exercise baselines") { skippingContext = true; continue }
            if skippingContext {
                if trimmed.isEmpty || lower.hasPrefix("## week ") || lower.hasPrefix("### week") { 
                    skippingContext = false 
                } else { 
                    continue 
                }
            }

            out.append(line)
        }

        // Ensure unique consecutive duplicates removed (helps when model streams repeats)
        var dedup: [String] = []
        for l in out {
            if dedup.last != l { dedup.append(l) }
        }
        var base = dedup.joined(separator: "\n")
        // Improve formatting: convert workout type labels to headings
        base = formatWorkoutTypeLabels(in: base)
        // For plans, normalize rest/recovery lines so a day is either training or rest, not both,
        // and fix any obviously inconsistent run durations using baseline pace.
        base = normalizeRestAndRecovery(in: base)
        base = fixRunDurations(in: base, baselineMinPerUnit: cachedBaselinePaceMinPerUnit)
        return base
    }

    // Convert workout type labels from bullets to headings for better formatting
    // e.g., "- Strength exercises:" → "#### Strength Exercises"
    private func formatWorkoutTypeLabels(in text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var out: [String] = []
        
        // Common workout type keywords that should be headings
        let workoutTypes = [
            "strength exercises", "strength training", "strength workout",
            "cardio exercises", "cardio training", "cardio workout", "cardio",
            "flexibility exercises", "flexibility training", "flexibility workout", "flexibility",
            "mobility exercises", "mobility training", "mobility workout", "mobility",
            "warm-up exercises", "warm-up", "warmup",
            "cool-down exercises", "cool-down", "cooldown",
            "core exercises", "core training", "core workout",
            "upper body", "lower body", "full body",
            "hiit workout", "hiit training",
            "stretching exercises", "stretching",
            "active recovery", "recovery workout"
        ]
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            
            // Check if this is a bullet point with a workout type label
            var isWorkoutTypeLabel = false
            var labelText = ""
            
            // Match "- Workout Type:" or "• Workout Type:" patterns
            if (lower.hasPrefix("- ") || lower.hasPrefix("• ")) {
                // Remove bullet and trim
                var content = trimmed
                if content.hasPrefix("- ") {
                    content.removeFirst(2)
                } else if content.hasPrefix("• ") {
                    content.removeFirst(2)
                }
                content = content.trimmingCharacters(in: .whitespaces)
                
                // Remove bold markers if present
                content = content.replacingOccurrences(of: "**", with: "")
                
                // Check if it ends with a colon (typical for category labels)
                if content.hasSuffix(":") {
                    let withoutColon = String(content.dropLast()).trimmingCharacters(in: .whitespaces)
                    let lowerWithoutColon = withoutColon.lowercased()
                    
                    // Check if this matches a workout type
                    for workoutType in workoutTypes {
                        if lowerWithoutColon == workoutType || 
                           lowerWithoutColon.contains(workoutType) && lowerWithoutColon.count < workoutType.count + 10 {
                            isWorkoutTypeLabel = true
                            // Capitalize properly
                            labelText = withoutColon.capitalized
                            break
                        }
                    }
                }
            }
            
            if isWorkoutTypeLabel && !labelText.isEmpty {
                // Convert to heading (#### for smaller heading)
                out.append("#### \(labelText)")
            } else {
                // Keep line as-is
                out.append(line)
            }
        }
        
        return out.joined(separator: "\n")
    }
    
    // Ensure that for each Day section, if there are any training lines present, we remove stray
    // "Rest Day"/"Active Recovery" lines. If the day is rest-only, keep a single rest label.
    private func normalizeRestAndRecovery(in text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var out: [String] = []

        var currentHeader: String? = nil
        var currentDetails: [String] = []

        func flush() {
            guard let header = currentHeader else { return }
            // Determine if day has any non-rest detail
            let cleanTokens: [(String, String)] = currentDetails.map { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                var s = t
                if s.hasPrefix("- ") { s.removeFirst(2) }
                if s.hasPrefix("• ") { s.removeFirst(2) }
                return (line, s.lowercased())
            }
            let hasTraining = cleanTokens.contains { !($0.1 == "rest day" || $0.1 == "active recovery") && !$0.1.isEmpty }
            var details: [String] = []
            if hasTraining {
                // Keep all non-rest lines, drop rest labels
                for (orig, low) in cleanTokens where !(low == "rest day" || low == "active recovery") {
                    details.append(orig)
                }
            } else {
                // Keep a single rest label (prefer Active Recovery if present)
                if cleanTokens.contains(where: { $0.1 == "active recovery" }) {
                    details = ["Active Recovery"]
                } else if cleanTokens.contains(where: { $0.1 == "rest day" }) {
                    details = ["Rest Day"]
                } else {
                    details = []
                }
            }
            out.append(header)
            out.append(contentsOf: details)
            currentHeader = nil
            currentDetails = []
        }

        func isDayHeader(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.range(of: "^#{1,3}\\s*Day\\s+\\d+(:|\\s).*$", options: .regularExpression) != nil { return true }
            if trimmed.range(of: "^[-•]\\s*Day\\s+\\d+(:|\\s).*$", options: .regularExpression) != nil { return true }
            if trimmed.range(of: "^Day\\s+\\d+(:|\\s).*$", options: .regularExpression) != nil { return true }
            return false
        }

        for line in lines {
            if isDayHeader(line) {
                flush()
                currentHeader = line
            } else if currentHeader != nil {
                currentDetails.append(line)
            } else {
                out.append(line)
            }
        }
        flush()
        return out.joined(separator: "\n")
    }

    // Compute a distance-weighted average pace (min per unit) from recent runs
    private func computeBaselinePaceMinutes() -> Double? {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -14, to: Date()) ?? Date()
        let now = Date()
        let descriptor = FetchDescriptor<RunningSession>(predicate: #Predicate { $0.date >= start && $0.date <= now })
        let recent = ((try? request.modelContext.fetch(descriptor)) ?? []).filter { ["running", "run"].contains($0.activityType.lowercased()) }
        var totalDuration: TimeInterval = 0
        var totalDistanceUnits: Double = 0
        for r in recent {
            let dist = UnitConverter.distance(r.distance, from: r.distanceUnit, to: request.distanceUnit)
            if dist.isFinite, dist > 0, r.duration.isFinite, r.duration > 0 {
                totalDuration += r.duration
                totalDistanceUnits += dist
            }
        }
        guard totalDistanceUnits > 0 else { return nil }
        return (totalDuration / 60.0) / totalDistanceUnits
    }

    // Adjust any run durations that conflict with a reasonable baseline pace
    private func fixRunDurations(in text: String, baselineMinPerUnit: Double?) -> String {
        guard let baseline = baselineMinPerUnit, baseline.isFinite, baseline > 0 else { return text }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var out: [String] = []
        let unit = request.distanceUnit.lowercased().contains("km") ? "km" : "mi"

        func timeString(from totalMinutes: Double) -> String? {
            guard let secs = Int(exactly: (totalMinutes * 60).rounded()) else { return nil }
            let h = secs / 3600
            let m = (secs % 3600) / 60
            let s = secs % 60
            if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
            return String(format: "%d:%02d", m, s)
        }

        func adjust(_ line: String) -> String {
            let lower = line.lowercased()
            guard lower.contains("run:") && (lower.contains(" mi") || lower.contains(" km")) else { return line }

            // Extract distance after "Run:" token
            guard let distRegex = try? NSRegularExpression(pattern: "run:\\s*([0-9]+(?:\\.[0-9]+)?)\\s*(mi|km)", options: [.caseInsensitive]) else { return line }
            let range = NSRange(line.startIndex..., in: line)
            guard let match = distRegex.firstMatch(in: line, range: range), match.numberOfRanges >= 3,
                  let dRange = Range(match.range(at: 1), in: line),
                  let uRange = Range(match.range(at: 2), in: line) else { return line }
            let distVal = Double(line[dRange]) ?? 0
            let unitFound = String(line[uRange]).lowercased()
            guard distVal > 0 else { return line }
            let distanceInUserUnit: Double = unitFound == unit ? distVal : (unitFound == "mi" ? distVal * 1.60934 : distVal / 1.60934)

            // Time patterns
            guard let hmsRegex = try? NSRegularExpression(pattern: "\\b(in|for)\\s+(\\d{1,3}):(\\d{2})(?::(\\d{2}))?", options: [.caseInsensitive]),
                  let minRegex = try? NSRegularExpression(pattern: "\\b(in|for)\\s+(\\d{1,3})\\s*(min|mins|minutes)", options: [.caseInsensitive]) else { return line }

            if let m = hmsRegex.firstMatch(in: line, range: range), m.numberOfRanges >= 4,
               let hRange = Range(m.range(at: 2), in: line), let mRange = Range(m.range(at: 3), in: line) {
                let sRange = m.numberOfRanges >= 5 ? Range(m.range(at: 4), in: line) : nil
                let hours = Int(line[hRange]) ?? 0
                let mins = Int(line[mRange]) ?? 0
                let secs = sRange.flatMap { Int(line[$0]) } ?? 0
                guard mins < 60, secs < 60 else { return line }
                let totalMin = sRange == nil ? Double(hours) + Double(mins) / 60
                    : Double(hours * 60 + mins) + Double(secs) / 60
                let pace = totalMin / max(distanceInUserUnit, 0.0001)
                if abs(pace - baseline) > 3.0 { // clamp outliers
                    let correctedMin = baseline * distanceInUserUnit
                    guard let newTime = timeString(from: correctedMin) else { return line }
                    let replRange = Range(m.range, in: line)!
                    return line.replacingCharacters(in: replRange, with: "in \(newTime)")
                }
                return line
            } else if let m = minRegex.firstMatch(in: line, range: range), m.numberOfRanges >= 3,
                      let mmRange = Range(m.range(at: 2), in: line) {
                let minsOnly = Double(line[mmRange]) ?? 0
                let pace = minsOnly / max(distanceInUserUnit, 0.0001)
                if abs(pace - baseline) > 3.0 {
                    let correctedMin = baseline * distanceInUserUnit
                    guard let newTime = timeString(from: correctedMin) else { return line }
                    let replRange = Range(m.range, in: line)!
                    return line.replacingCharacters(in: replRange, with: "in \(newTime)")
                }
                return line
            }
            return line
        }

        for l in lines { out.append(adjust(l)) }
        return out.joined(separator: "\n")
    }

    private var promptText: String {
        request.extraContext.isEmpty
            ? "Weekly Training Plan (\(request.goal.capitalized) Goal)"
            : "Weekly Plan: \(request.extraContext)"
    }

    private func makeConversation() -> AIConversation {
        AIConversation(id: conversationID, mode: "plan", goal: request.goal, prompt: promptText,
                       response: content, model: WorkoutPlanGenerator.shared.persistenceModelIdentifier(),
                       structuredPlanJSON: structuredPlanJSON)
    }

    private func save() {
        guard canUseResponse else { return }
        let id = conversationID
        let descriptor = FetchDescriptor<AIConversation>(
            predicate: #Predicate { $0.id == id }
        )
        do {
            try PersistenceSave.transaction(modelContext) {
                let convo: AIConversation
                let matches = try modelContext.fetch(descriptor)
                guard matches.count <= 1 else { throw CoachRepositoryError.invalidValue("ambiguous conversation") }
                if let existing = matches.first {
                    convo = existing
                    convo.date = Date()
                    convo.mode = "plan"
                    convo.goal = request.goal
                    convo.prompt = promptText
                    convo.response = content
                    convo.model = WorkoutPlanGenerator.shared.persistenceModelIdentifier()
                    convo.structuredPlanJSON = structuredPlanJSON
                } else {
                    convo = makeConversation()
                    modelContext.insert(convo)
                }
            }
            showSaved = true
        } catch { errorText = "Couldn’t save this conversation. Please try again." }
    }
    
    private func saveAsTemplates() {
        if CoachPersistence.isLocal(modelContext) {
            do {
                guard let structuredPlanJSON else {
                    errorText = "This response has no structured program. Copy its guidance into a manual Coach draft and review each prescription."
                    return
                }
                let document = try CoachLegacyPlanAdapter.draft(json: structuredPlanJSON, sourceID: conversationID, goal: request.goal)
                coachDraft = CoachLegacyDraftRequest(document: document)
            } catch { errorText = "Review this legacy plan manually: \(error.localizedDescription)" }
            return
        }
        let tempConvo = makeConversation()

        // Create templates from the plan (structured JSON preferred; includes rest/recovery days)
        let templates: [WorkoutTemplate]
        do {
            templates = try WorkoutTemplateService.shared.createTemplatesFromPlan(
                conversation: tempConvo, context: modelContext
            )
        } catch {
            errorText = "Couldn’t save the workout templates. Please try again."
            return
        }
        guard !templates.isEmpty else {
            errorText = "This response doesn’t contain any workout days. Try generating a more specific plan."
            return
        }

        let trainingPlan = TrainingPlanService.shared.createOrUpdateAIPlan(
            conversation: tempConvo,
            templates: templates,
            context: modelContext,
            activate: true
        )
        
        createdTemplatesCount = templates.count
        if trainingPlan != nil {
            showTemplateSuccess = true
            Haptics.notify(.success)
        } else {
            errorText = "The templates were saved, but the plan couldn’t be activated. Please try again."
            Haptics.notify(.warning)
        }
    }
}

// MARK: - Bottom Action Bar
private extension AIConversationSheet {
    @ViewBuilder var bottomActionBar: some View {
        if canUseResponse {
            VStack(spacing: 0) {
                Divider()
                    .opacity(0.15)

                HStack(spacing: 12) {
                    Button { saveAsTemplates() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text.fill")
                            Text("Activate Plan")
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(AppTheme.accentColor))
                    }

                    Button { showScheduleOptions = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "calendar.badge.plus")
                            Text("Schedule")
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(AppTheme.textColor.opacity(0.10)))
                    }

                    Spacer()

                    Button { showShare = true } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(AppTheme.textColor)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(AppTheme.textColor.opacity(0.10)))
                    }
                    .accessibilityLabel("Share plan")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
            )
        }
    }
}

#Preview {
    AIConversationSheet(request: WorkoutPlanRequest(goal: "maintain", extraContext: "", weightUnit: "lbs", distanceUnit: "mi", modelContext: PersistenceController.preview.container.mainContext))
        .modelContainer(PersistenceController.preview.container)
}
