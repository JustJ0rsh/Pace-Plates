import SwiftUI
import SwiftData
import EventKit

struct AIHistoryView: View {
    @Query(sort: [SortDescriptor<AIConversation>(\.date, order: .reverse)]) var conversations: [AIConversation]
    @AppStorage(AppTheme.storageKey) private var appTheme: AppThemeOption = .appDefault
    // Captured as models rather than offsets so the confirmation survives any
    // reordering that happens while the dialog is up.
    @State private var deletionFailed = false
    @State private var conversationsPendingDeletion: [AIConversation] = []

    var body: some View {
        Group {
            if conversations.isEmpty {
                ContentUnavailableView(
                    "No AI History Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Generated plans and saved AI questions will appear here.")
                )
            } else {
                List {
                    ForEach(conversations) { convo in
                        NavigationLink(destination: AIHistoryDetailView(convo: convo)) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: convo.mode == "plan" ? "calendar" : "bubble.left.fill")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.secondaryTextColor)
                                    Text(convo.mode == "plan" ? "Workout Plan" : "Question")
                                        .font(.subheadline).bold()
                                        .foregroundStyle(AppTheme.secondaryTextColor)
                                    Spacer()
                                    Text(convo.date, style: .date)
                                        .foregroundStyle(AppTheme.secondaryTextColor)
                                        .font(.caption)
                                }
                                Text(displayTitle(for: convo))
                                    .lineLimit(2)
                                    .foregroundStyle(AppTheme.textColor)
                                    .font(.body)
                            }
                        }
                    }
                    .onDelete(perform: requestDelete)
                }
            }
        }
        .navigationTitle("AI History")
        .toolbar {
            if !conversations.isEmpty {
                EditButton()
            }
        }
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
        .appBackground(AppTheme.gradientAI)
        .foregroundColor(AppTheme.textColor)
        .confirmationDialog(
            conversationsPendingDeletion.count == 1
                ? "Delete this conversation?"
                : "Delete \(conversationsPendingDeletion.count) conversations?",
            isPresented: Binding(
                get: { !conversationsPendingDeletion.isEmpty },
                set: { if !$0 { conversationsPendingDeletion = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { deletePending() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Generated plans and answers can't be recovered once deleted.")
        }
        .alert("Couldn’t delete history. Please try again.", isPresented: $deletionFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func requestDelete(at offsets: IndexSet) {
        conversationsPendingDeletion = offsets.compactMap { index in
            conversations.indices.contains(index) ? conversations[index] : nil
        }
    }

    private func deletePending() {
        let targets = conversationsPendingDeletion
        conversationsPendingDeletion = []
        guard let modelContext = targets.first?.modelContext else { deletionFailed = true; return }
        do {
            try PersistenceSave.transaction(modelContext) {
                for conversation in targets { modelContext.delete(conversation) }
            }
        } catch { deletionFailed = true }
    }
    
    private func displayTitle(for convo: AIConversation) -> String {
        if !convo.prompt.isEmpty {
            return convo.prompt
        }
        
        let lines = convo.response.components(separatedBy: .newlines)
        let meaningfulLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        
        if let firstLine = meaningfulLines.first {
            let cleaned = firstLine.replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
            return cleaned.trimmingCharacters(in: .whitespaces)
        }
        
        return "(No title)"
    }
}

struct AIHistoryDetailView: View {
    @Environment(\.modelContext) private var modelContext
    let convo: AIConversation
    @State private var showShare = false
    @AppStorage("useStructuredPlanView") private var useStructuredPlanView: Bool = false
    @State private var showScheduleOptions = false
    @State private var showTemplateSuccess = false
    @State private var showDaySelection = false
    @State private var templateError: String?
    @State private var availableWorkoutDays: [(index: Int, title: String, type: String)] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header with mode and date
                HStack {
                    Image(systemName: convo.mode == "plan" ? "calendar" : "bubble.left.fill")
                    Text(convo.mode == "plan" ? "Workout Plan" : "Question")
                        .font(.headline)
                    Spacer()
                    Text(convo.date, style: .date)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }
                
                // Show the prompt/title if available
                if !convo.prompt.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Prompt")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryTextColor)
                        Text(convo.prompt)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.accentColor.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                
                // Response content: structured cards when enabled and available; otherwise Markdown
                VStack(alignment: .leading, spacing: 4) {
                    Text("Response")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                    
                    response
                }
                
                // Action buttons
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Spacer()
                        
                        // Schedule to calendar (only for workout plans)
                        if convo.mode == "plan" {
                            Button {
                                showScheduleOptions = true
                            } label: {
                                Label("Add to Calendar", systemImage: "calendar.badge.plus")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.bordered)
                        }
                        
                        Button { showShare = true } label: { 
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderedProminent)
                        
                        Spacer()
                    }
                    
                    // Use as Template button (only for workout plans with structured data)
                    if convo.mode == "plan", convo.structuredPlanJSON != nil {
                        Button {
                            // Check available workout days
                            availableWorkoutDays = WorkoutTemplateService.shared.getAvailableWorkoutDays(from: convo)
                            if availableWorkoutDays.count > 1 {
                                showDaySelection = true
                            } else if let firstDay = availableWorkoutDays.first {
                                createTemplate(dayIndex: firstDay.index)
                            } else {
                                templateError = "This response doesn’t contain a workout day to save."
                            }
                        } label: {
                            Label("Use as Template", systemImage: "doc.badge.plus")
                                .font(.subheadline)
                        }
                        .buttonStyle(.bordered)
                        .tint(.green)
                    }
                }
                .padding(.top, 8)
            }
            .padding()
        }
        .navigationTitle("Saved Conversation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
        .appBackground(AppTheme.gradientAI)
        .foregroundColor(AppTheme.textColor)
        .sheet(isPresented: $showShare) { ShareSheet(items: [convo.response]) }
        .modifier(PlanSchedule(isPresented: $showScheduleOptions, canSchedule: true,
                               loadingStyle: AppTheme.secondaryTextColor, conversation: { convo }))
        .alert("Template Unavailable", isPresented: Binding(
            get: { templateError != nil },
            set: { if !$0 { templateError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(templateError ?? "") }
        .alert("Template Created", isPresented: $showTemplateSuccess) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Workout template has been created! You can now start a workout from this template in the Workouts tab.")
        }
        .sheet(isPresented: $showDaySelection) {
            NavigationStack {
                List {
                    ForEach(availableWorkoutDays, id: \.index) { day in
                        Button {
                            showDaySelection = false
                            createTemplate(dayIndex: day.index)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(day.title)
                                    .font(.headline)
                                    .foregroundColor(AppTheme.textColor)
                                Text(day.type)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondaryTextColor)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .navigationTitle("Select Workout Day")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showDaySelection = false }
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    private var response: some View {
        #if canImport(FoundationModels)
        if useStructuredPlanView, let json = convo.structuredPlanJSON, let cards = try? StructuredPlanCards(json: json) {
            responseCard(cards)
        } else {
            markdownResponse
        }
        #else
        markdownResponse
        #endif
    }

    @ViewBuilder
    private var markdownResponse: some View {
        if convo.response.isEmpty {
            Text("(empty)")
                .font(.body)
                .foregroundStyle(AppTheme.secondaryTextColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(AppTheme.textColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            responseCard(MarkdownView(text: convo.response))
        }
    }

    private func responseCard(_ response: some View) -> some View {
        response
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 12)
                        .fill(
                            LinearGradient(
                                colors: [AppTheme.textColor.opacity(0.08), AppTheme.textColor.opacity(0.02)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(AppTheme.textColor.opacity(0.15), lineWidth: 1)
            )
    }

    private func createTemplate(dayIndex: Int) {
        do {
            let templates = try WorkoutTemplateService.shared.createTemplatesFromPlan(
                conversation: convo, context: modelContext, dayIndex: dayIndex
            )
            guard !templates.isEmpty else {
                templateError = "This response doesn’t contain the selected workout day."
                return
            }
            showTemplateSuccess = true
            Haptics.notify(.success)
        } catch {
            templateError = "Couldn’t save this template. Please try again."
        }
    }
}

struct PlanSchedule<LoadingStyle: ShapeStyle>: ViewModifier {
    @Binding var isPresented: Bool
    let canSchedule: Bool
    let loadingStyle: LoadingStyle
    let conversation: () -> AIConversation

    @AppStorage("selectedCalendarIdentifier") private var selectedCalendarIdentifier: String?
    @State private var scheduleStartTime = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var scheduleDurationMin = 60
    @State private var showCalendarSuccess = false
    @State private var calendarError: String?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                ScheduleOptions(startTime: $scheduleStartTime, duration: $scheduleDurationMin,
                                isPresented: $isPresented, errorMessage: $calendarError,
                                preferredCalendar: selectedCalendarIdentifier,
                                canSchedule: canSchedule, loadingStyle: loadingStyle,
                                schedule: scheduleToCalendar)
            }
            .alert("Added to Calendar", isPresented: $showCalendarSuccess) {
                Button("OK") { }
            } message: {
                Text("Your workout plan has been added to your calendar with reminders.")
            }
            .alert("Calendar Access", isPresented: .constant(calendarError != nil)) {
                Button("Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    calendarError = nil
                }
                Button("Cancel", role: .cancel) { calendarError = nil }
            } message: {
                Text(calendarError ?? "Calendar access is required to add events. In Settings, enable Calendars for this app.")
            }
    }

    private func scheduleToCalendar(_ calendarID: String) {
        selectedCalendarIdentifier = calendarID
        isPresented = false
        let plan = conversation()
        let start = Calendar.current.dateComponents([.hour, .minute], from: scheduleStartTime)
        let duration = scheduleDurationMin
        Task {
            do {
                try await WorkoutCalendarService.shared.scheduleWorkoutPlan(
                    plan, startHour: start.hour, startMinute: start.minute,
                    durationMinutes: duration, calendarIdentifier: calendarID
                )
                showCalendarSuccess = true
                Haptics.notify(.success)
            } catch {
                calendarError = error.localizedDescription
                Haptics.notify(.error)
            }
        }
    }
}

private struct ScheduleOptions<LoadingStyle: ShapeStyle>: View {
    @Binding var startTime: Date
    @Binding var duration: Int
    @Binding var isPresented: Bool
    @Binding var errorMessage: String?
    let preferredCalendar: String?
    let canSchedule: Bool
    let loadingStyle: LoadingStyle
    let schedule: (String) -> Void

    @State private var loadedCalendars = false
    @State private var availableCalendars: [EKCalendar] = []
    @State private var selectedCalendar: EKCalendar?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Start time", selection: $startTime, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.compact)

                    HStack {
                        Text("Duration")
                        Spacer()
                        Stepper(value: $duration, in: 15...180, step: 15) {
                            Text("\(duration) min")
                        }
                    }
                } header: {
                    Text("Workout Time")
                }

                Section {
                    if availableCalendars.isEmpty {
                        Text(loadedCalendars ? "No writable calendars. Add a calendar in the Calendar app and try again." : "Loading calendars...")
                            .foregroundStyle(loadingStyle)
                    } else {
                        Picker("Calendar", selection: $selectedCalendar) {
                            ForEach(availableCalendars, id: \.calendarIdentifier) { calendar in
                                HStack {
                                    Circle()
                                        .fill(Color(cgColor: calendar.cgColor))
                                        .frame(width: 12, height: 12)
                                    Text(calendar.title)
                                }
                                .tag(calendar as EKCalendar?)
                            }
                        }
                        .pickerStyle(.navigationLink)
                    }
                } header: {
                    Text("Calendar")
                } footer: {
                    Text("Events will be added to the selected calendar")
                }
            }
            .navigationTitle("Schedule Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule") {
                        if let selectedCalendar { schedule(selectedCalendar.calendarIdentifier) }
                    }
                    .disabled(!canSchedule || selectedCalendar == nil)
                }
            }
            .task {
                do {
                    try await WorkoutCalendarService.shared.requestAccess()
                    guard !Task.isCancelled else { return }
                    let calendars = WorkoutCalendarService.shared.getWritableCalendars()
                    loadedCalendars = true
                    availableCalendars = calendars
                    // Returning from the picker can reload the form before the choice is saved.
                    let selection = selectedCalendar?.calendarIdentifier ?? preferredCalendar
                    selectedCalendar = calendars.first { $0.calendarIdentifier == selection } ?? calendars.first
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = error.localizedDescription
                    isPresented = false
                }
            }
        }
    }
}
