import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import CoreLocation
import UIKit
import UserNotifications

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    private let launchConfiguration = AppLaunchConfiguration.current
    @AppStorage("measurementSystem") private var measurementSystem: String = "imperial" // "metric" or "imperial"
    @AppStorage(AppTheme.storageKey) private var appTheme: AppThemeOption = .appDefault
    @AppStorage("weightUnit") private var weightUnit = "lbs"
    @AppStorage("weightGoal") private var weightGoal: String = "lose" // lose | maintain | gain
    @AppStorage("heightUnit") private var heightUnit: String = "in" // or "cm"
    // Age, sex, height, and goal weight are personal data and live in the
    // Keychain-backed profile store rather than UserDefaults.
    @Bindable private var profile = UserProfileStore.shared
    /// The segmented picker has no "not set" state, so an unset sex displays as
    /// Male (the previous UserDefaults default) without writing anything back.
    private var sexSelection: Binding<String> {
        Binding(
            get: { profile.sex.isEmpty ? "male" : profile.sex },
            set: { profile.sex = $0 }
        )
    }
    @AppStorage("experienceLevel") private var experienceLevel: String = "beginner" // "beginner" or "experienced"
    @AppStorage("useStructuredPlanView") private var useStructuredPlanView: Bool = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var conversionError = false
    @State private var notificationsDenied = false
    @State private var triedNotificationSettings = false
    @State private var settingsUnavailable = false
    @AppStorage("enableWeeklyWeightReminder") private var enableWeeklyWeightReminder: Bool = false
    @AppStorage("showVitalsOnHome") private var showVitalsOnHome: Bool = true
    @AppStorage(WearableDevicePreference.storageKey) private var preferredWearableRaw = WearableDevicePreference.none.rawValue
    @AppStorage("enableBackgroundRunTracking") private var enableBackgroundRunTracking: Bool = true
    @AppStorage("runsLastHealthImportAt") private var runsLastHealthImportAt: Double = 0
    @AppStorage("weightLastHealthImportAt") private var weightLastHealthImportAt: Double = 0
    @State private var showHeightPicker: Bool = false
    @State private var showGoalWeightPicker: Bool = false
    // Reminder prefs
    @AppStorage("reminderWeekday") private var reminderWeekday: Int = 2
    @AppStorage("reminderHour") private var reminderHour: Int = 9
    @AppStorage("reminderMinute") private var reminderMinute: Int = 0
    @State private var reminderTime: Date = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var confirmExport: Bool = false
    @State private var isProcessingBackup = false
    @State private var confirmImport: Bool = false
    @State private var confirmDedup: Bool = false
    @State private var isRefreshingHealthData: Bool = false
    @State private var showHealthSyncResult: Bool = false
    @State private var healthSyncResultMessage: String = ""
    @State private var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    private let locationManager = CLLocationManager()
    #if DEBUG
    @State private var confirmAddSampleData: Bool = false
    @State private var confirmRemoveSampleData: Bool = false
    #endif

    var body: some View {
        settingsList
        .accessibilityIdentifier("settings.ready")
        // Force the insetGrouped table to rebuild when the theme changes.
        // This prevents the "Theme" row from briefly showing stale system row colors during transitions.
        .id(appTheme)
        .transaction { tx in
            tx.animation = nil
        }
        .listStyle(.insetGrouped)
        .appBackground(AppTheme.gradientSettings)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
        .onAppear {
            profile.retryLoadingIfUnavailable()
            if !launchConfiguration.shouldSkipAutomationSideEffects {
                loadProfileFromHealthKit()
                refreshLocationAuthorizationStatus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            profile.retryLoadingIfUnavailable()
            if !launchConfiguration.shouldSkipAutomationSideEffects {
                refreshLocationAuthorizationStatus()
            }
        }
    }

    private var settingsList: some View {
        List {
            CloudHistoryStatusSettingsSection(controller: PersistenceController.shared)
            unitsSection
            appearanceSection
            profileSection
            goalsSection
            homeScreenSection
            appleWatchSection
            remindersSection
            advancedSection
            aboutSection
        }
    }

    private var unitsSection: some View {
        Section("Units") {
            Picker("Measurement System", selection: Binding(get: { measurementSystem }, set: { updateMeasurementSystem(to: $0) })) {
                Text("Metric").tag("metric")
                Text("Imperial").tag("imperial")
            }
            .pickerStyle(.segmented)
            .disabled(!profile.isAvailable)
            .alert("Couldn’t change units", isPresented: $conversionError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check that your profile and history are available, then try again.")
            }
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            NavigationLink {
                ThemePickerView(appTheme: $appTheme)
            } label: {
                HStack {
                    Text("Theme")
                    Spacer()
                    Text(appTheme.displayName)
                        .foregroundStyle(AppTheme.secondaryTextColor)
                }
            }
        }
    }

    private var profileSection: some View {
        Section("Profile") {
            if profile.needsUnitReview {
                Text("The units for your saved measurements are unknown. Re-enter height and goal weight using the units shown; your original values are kept until you replace them.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("profile.units.review_required")
            }
            if let error = profile.storageError { Text(error).foregroundStyle(.red).accessibilityIdentifier("profile.save.error") }
            if !profile.isAvailable { Button("Try Loading Profile Again") { profile.retryLoadingIfUnavailable() } }
            Picker("Sex", selection: sexSelection) {
                Text("Male").tag("male")
                Text("Female").tag("female")
            }
            .pickerStyle(.segmented)

            Picker("Experience Level", selection: $experienceLevel) {
                Text("New to Working Out").tag("beginner")
                Text("Experienced").tag("experienced")
            }
            .pickerStyle(.segmented)

            ageRow
            heightRow
            goalWeightRow
        }
    }

    private var ageRow: some View {
        Picker("Age", selection: $profile.age) {
            Text("Not Set").tag(0)
            ForEach(13...120, id: \.self) { value in
                Text("\(value)").tag(value)
            }
        }
        .pickerStyle(.menu)
    }

    private var heightRow: some View {
        Button {
            showHeightPicker = true
        } label: {
            HStack {
                Text("Height")
                Spacer()
                Text(heightDisplayValue)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showHeightPicker) {
            HeightPickerSheet(heightUnit: $heightUnit, heightValue: $profile.heightValue)
                .presentationDetents([.height(340), .medium])
                .presentationDragIndicator(.visible)
        }
    }

    private var goalWeightRow: some View {
        Button {
            showGoalWeightPicker = true
        } label: {
            HStack {
                Text("Goal Weight")
                Spacer()
                Text(goalWeightDisplayValue)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showGoalWeightPicker) {
            GoalWeightPickerSheet(
                weightUnit: weightUnit,
                targetWeight: $profile.targetWeight
            )
            .presentationDetents([.height(340), .medium])
            .presentationDragIndicator(.visible)
        }
    }

    private var goalsSection: some View {
        Section("Goals") {
            Picker("Weight Goal", selection: $weightGoal) {
                Text("Lose").tag("lose")
                Text("Maintain").tag("maintain")
                Text("Gain").tag("gain")
            }
            .pickerStyle(.segmented)
        }
    }

    private var homeScreenSection: some View {
        Section("Home Screen") {
            Toggle(isOn: $showVitalsOnHome) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Show Vitals Section")
                    Text("Display health vitals like heart rate, steps, and sleep on the home screen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Wearable", selection: preferredWearableBinding) {
                ForEach(WearableDevicePreference.allCases) { wearable in
                    Text(wearable.displayName).tag(wearable)
                }
            }
            .pickerStyle(.menu)
            .accessibilityHint("Changes which Apple Health vitals appear on the Home screen")

            Text(wearableVitalsDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var appleWatchSection: some View {
        let watch = WatchConnectivityManager.shared
        return Section("Apple Watch App") {
            HStack {
                Label("Watch Status", systemImage: "applewatch")
                Spacer()
                Text(watchConnectionStatusText(watch))
                    .foregroundStyle(.secondary)
            }

            if watch.pendingImportCount > 0 {
                Button {
                    _ = watch.drainPendingImportsIfReady()
                } label: {
                    Label("Import \(watch.pendingImportCount) Pending Watch Workout\(watch.pendingImportCount == 1 ? "" : "s")", systemImage: "arrow.down.circle.fill")
                }
            }

            if let title = watch.lastSyncedWorkoutTitle, let syncedAt = watch.lastSyncedAt {
                HStack {
                    Text("Last Watch Workout")
                    Spacer()
                    Text("\(title) · \(syncedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Button {
                watch.pushCompanionContextIfReady(force: true)
            } label: {
                Label("Sync Templates & Recents to Watch", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!watch.isPaired || !watch.isWatchAppInstalled)

            if let error = watch.lastSyncError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else {
                Text("Log workouts and sets on your Apple Watch even offline. Completed workouts push automatically to your iPhone when connected.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func watchConnectionStatusText(_ watch: WatchConnectivityManager) -> String {
        if !watch.isSupported { return "Unavailable" }
        if !watch.isPaired { return "Not Paired" }
        if !watch.isWatchAppInstalled { return "App Not Installed" }
        if watch.isReachable { return "Connected" }
        return "Paired (Standby)"
    }

    private var preferredWearableBinding: Binding<WearableDevicePreference> {
        Binding(
            get: { WearableDevicePreference(rawValue: preferredWearableRaw) ?? .none },
            set: { preferredWearableRaw = $0.rawValue }
        )
    }

    private var wearableVitalsDescription: String {
        switch preferredWearableBinding.wrappedValue {
        case .none:
            return "Shows general activity and sleep data available in Apple Health."
        case .appleWatch:
            return "Prioritizes heart rate, HRV, respiratory rate, blood oxygen, temperature, sleep, steps, and VO2 Max when your Watch provides them."
        case .ouraRing:
            return "Prioritizes Oura-synced heart rate, respiratory rate, sleep, steps, and active energy. Sleep Score is estimated from Apple Health sleep data."
        case .fitbit:
            return "Shows Fitbit-attributed activity, heart, sleep, oxygen, and respiratory data when Fitbit or a compatible sync app writes it to Apple Health."
        }
    }

    private var remindersSection: some View {
        Section("Reminders") {
            Toggle(isOn: $enableWeeklyWeightReminder) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Weekly Weight Reminder")
                    Text("Reminds you to log your weight weekly.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: enableWeeklyWeightReminder) { _, newValue in
                updateWeeklyWeightReminder(isEnabled: newValue)
            }

            if notificationsDenied {
                Text("In Settings, open Apps → Pace & Plates → Notifications and turn on Allow Notifications. Then return here to enable the weekly reminder.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(triedNotificationSettings ? "Open App Settings" : "Open Notification Settings") {
                    Task { await openReminderSettings() }
                }
                .accessibilityIdentifier("reminders.openSettings")
                if settingsUnavailable {
                    Text("Couldn’t open Settings. Follow the steps above to allow notifications.")
                        .font(.footnote)
                }
            } else if enableWeeklyWeightReminder {
                reminderScheduleControls
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refreshNotificationPermission()
        }
    }

    @MainActor
    private func openReminderSettings() async {
        settingsUnavailable = false
        // Settings can accept a link without displaying the requested pane.
        // On return with permission still denied, offer the app page instead.
        if !triedNotificationSettings {
            triedNotificationSettings = true
            if let notifications = URL(string: UIApplication.openNotificationSettingsURLString),
               await UIApplication.shared.open(notifications) { return }
        }
        if let app = URL(string: UIApplication.openSettingsURLString),
           await UIApplication.shared.open(app) { return }
        settingsUnavailable = true
    }

    private func refreshNotificationPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled else { return }
        notificationsDenied = settings.authorizationStatus == .denied
        if notificationsDenied {
            if enableWeeklyWeightReminder { enableWeeklyWeightReminder = false }
        } else {
            triedNotificationSettings = false
            settingsUnavailable = false
        }
    }

    private var reminderScheduleControls: some View {
        Group {
            Picker("Day", selection: $reminderWeekday) {
                Text("Sun").tag(1)
                Text("Mon").tag(2)
                Text("Tue").tag(3)
                Text("Wed").tag(4)
                Text("Thu").tag(5)
                Text("Fri").tag(6)
                Text("Sat").tag(7)
            }
            .onChange(of: reminderWeekday) { _, _ in
                scheduleWeeklyWeightReminder()
            }

            DatePicker("Time", selection: $reminderTime, displayedComponents: .hourAndMinute)
                .onChange(of: reminderTime) { _, newTime in
                    updateReminderTime(to: newTime)
                }
                .onAppear(perform: initializeReminderTimePicker)
        }
    }

    private var advancedSection: some View {
        Section("Advanced") {
            NavigationLink {
                LazySettingsDestination {
                    healthSyncSettingsPage
                }
            } label: {
                Label("Health & Sync", systemImage: "heart.text.square")
            }

            Toggle(isOn: $useStructuredPlanView) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Structured Plan View")
                    Text("Display saved AI plans as interactive cards when structured data is available.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                LazySettingsDestination {
                    backupDataSettingsPage
                }
            } label: {
                Label("Backup & Data", systemImage: "externaldrive")
            }

            #if DEBUG
            NavigationLink {
                LazySettingsDestination {
                    developerSettingsPage
                }
            } label: {
                Label("Developer", systemImage: "hammer")
            }
            #endif
        }
    }

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Text("Version")
                .foregroundColor(AppTheme.textColor)
                Spacer()
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func updateMeasurementSystem(to newValue: String) {
        guard newValue != measurementSystem else { return }
        do {
            try PersistenceSave.transaction(modelContext, save: { context in
                guard try profile.changeMeasurementSystem(to: newValue, saveHistory: { try context.save() }) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }) {
                try applyMeasurementSystemChange(newValue)
            }
        } catch {
            conversionError = true
        }
    }

    private func updateWeeklyWeightReminder(isEnabled: Bool) {
        if isEnabled {
            ReminderService.scheduleIfEnabled()
        } else {
            ReminderService.cancelWeeklyWeightReminder()
            Task { await refreshNotificationPermission() }
        }
    }

    private func scheduleWeeklyWeightReminder() {
        ReminderService.scheduleWeeklyWeightReminder(
            weekday: reminderWeekday,
            hour: reminderHour,
            minute: reminderMinute
        )
    }

    private func updateReminderTime(to newTime: Date) {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: newTime)
        reminderHour = comps.hour ?? 9
        reminderMinute = comps.minute ?? 0
        scheduleWeeklyWeightReminder()
    }

    private func initializeReminderTimePicker() {
        guard let date = Calendar.current.date(
            bySettingHour: reminderHour,
            minute: reminderMinute,
            second: 0,
            of: Date()
        ) else {
            return
        }

        reminderTime = date
    }

    private func settingsSubpage<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        List {
            content()

            Color.clear
                .frame(height: 72)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .id(appTheme)
        .transaction { tx in
            tx.animation = nil
        }
        .listStyle(.insetGrouped)
        .appBackground(AppTheme.gradientSettings)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .navigationBar)
    }

    private var healthSyncSettingsPage: some View {
        settingsSubpage(title: "Health & Sync") {
            Section("Tracking") {
                Toggle(isOn: $enableBackgroundRunTracking) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Background Run Tracking")
                        Text("Keep recording an activity when your screen locks or you switch apps. Works with \"While Using\" or \"Always\" location access.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: enableBackgroundRunTracking) { _, isEnabled in
                    if isEnabled {
                        requestLocationIfNeeded()
                    }
                }

                if enableBackgroundRunTracking && locationAuthorizationStatus == .notDetermined {
                    Button("Allow Location Access") {
                        requestLocationIfNeeded()
                    }
                    .foregroundStyle(AppTheme.accentColor)
                }

                if enableBackgroundRunTracking {
                    Text(backgroundLocationStatusDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Apple Health") {
                Button {
                    refreshHealthDataNow()
                } label: {
                    HStack(spacing: 10) {
                        if isRefreshingHealthData {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Text(isRefreshingHealthData ? "Refreshing Health Data..." : "Refresh Health Data Now")
                    }
                }
                .disabled(isRefreshingHealthData)

                Text("Imports recent runs and weight entries from Apple Health.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .alert("Health Sync", isPresented: $showHealthSyncResult) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(healthSyncResultMessage)
        }
    }

    private var backupDataSettingsPage: some View {
        settingsSubpage(title: "Backup & Data") {
            Section("Backup") {
                if isProcessingBackup { ProgressView("Processing backup…") }
                Button {
                    confirmExport = true
                } label: {
                    Label("Export Data", systemImage: "square.and.arrow.up")
                }
                .disabled(isProcessingBackup)

                Button {
                    confirmImport = true
                } label: {
                    Label("Import Data", systemImage: "square.and.arrow.down")
                }
                .disabled(isProcessingBackup)
            }

            CoachBackupStatusSection()

            Section("Backup contents") {
                Toggle("Include progress photos", isOn: $includeCoachPhotosInBackup)
                    .disabled(isProcessingBackup)
                Text(includeCoachPhotosInBackup ? "History backup includes app-owned photos and their metadata." : "History backup excludes progress photos. Your app copies remain on this device.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Data") {
                Button {
                    confirmDedup = true
                } label: {
                    Label("Remove All Duplicates", systemImage: "sparkles")
                        .foregroundStyle(AppTheme.accentColor)
                }

                Button(role: .destructive) {
                    confirmDeleteAll = true
                } label: {
                    Label("Delete All Data", systemImage: "trash.slash")
                }
            }
            .disabled(isProcessingBackup)

            Section("Privacy") {
                Link(destination: URL(string: "https://paceandplates.com/privacy")!) {
                    Label("Privacy Policy", systemImage: "doc.text")
                }
            }
        }
        // Present from the visible destination, since the Settings root is offscreen.
        .sheet(item: $exportURL, onDismiss: {
            exportURL = nil
            // The share sheet has finished handing the file off; remove the
            // plaintext copy from tmp instead of waiting for the system to purge it.
            if let url = lastExportedBackupURL {
                try? FileManager.default.removeItem(at: url)
                lastExportedBackupURL = nil
            }
        }) { item in
            ShareSheet(items: [item.url]) { completed in
                if completed, let date = item.completeAsOf {
                    CoachBackupReminder.recordExport(at: date)
                }
            }
        }
        .alert("Backup & Data", isPresented: $showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .alert("Export Data?", isPresented: $confirmExport) {
            Button("Cancel", role: .cancel) {}
            Button("Export") { exportTapped() }
        } message: {
            Text("This creates an unencrypted backup file containing your workouts, runs with GPS routes, body weight history, AI coach conversations, and Coach plans, results, nutrition, recovery check-ins, and measurements\(includeCoachPhotosInBackup ? ", plus progress photos" : "")." + " Only share or store it somewhere you trust.")
        }
        .alert("Import Data?", isPresented: $confirmImport) {
            Button("Cancel", role: .cancel) {}
            Button("Import") { showImporter = true }
        } message: {
            Text("Records from the backup are added to your history. Items that already exist here are kept and not overwritten. Workouts, runs, weight, and plans can sync through iCloud when enabled; additional Coach records and photos stay on this device."
                 + (importMayDuplicateCloudHistory
                    ? " iCloud history hasn’t downloaded to this device yet. Importing now can add copies of workouts that arrive from iCloud later. Waiting until your history appears is safer."
                    : ""))
        }
        .alert("Remove Duplicates?", isPresented: $confirmDedup) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { deduplicateAllData() }
        } message: {
            Text("Remove duplicate workouts, runs, weight entries, and exercise definitions? Templates will be kept.")
        }
        .alert("Delete All Data?", isPresented: $confirmDeleteAll) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteAllLocal() }
        } message: {
            let cloud = PersistenceController.shared.isCloudBacked
            let coachLocal = PersistenceController.shared.isCoachLocal
            Text(
                cloud
                    ? "This removes current app history from this device and syncs its deletion through iCloud when available. Additional Coach records and app-owned photos are removed from this device. Retained recovery copies, Apple Health data, original library photos, and exported backups are kept. This action cannot be undone."
                    : coachLocal
                    ? "This removes current app history and app-owned photos from this device. Retained recovery copies, existing iCloud records, Apple Health data, original library photos, and exported backups are kept. This action cannot be undone."
                    : "This removes Pace & Plates data from this device. It does not delete workouts or measurements from Apple Health. This action cannot be undone."
            )
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .data]) { result in
            switch result {
            case .success(let url):
                importFrom(url: url)
            case .failure(let err):
                alertMessage = "Import failed: \(err.localizedDescription)"
                showAlert = true
            }
        }
    }

    #if DEBUG
    private var developerSettingsPage: some View {
        settingsSubpage(title: "Developer") {
            Section("Debug") {
                Button {
                    confirmAddSampleData = true
                } label: {
                    Label("Add Sample Data (1 Month)", systemImage: "plus.rectangle.on.folder")
                }

                Button(role: .destructive) {
                    confirmRemoveSampleData = true
                } label: {
                    Label("Remove Sample Data", systemImage: "trash")
                }
            }
        }
        .modifier(DebugSampleDataAlerts(
            confirmAddSampleData: $confirmAddSampleData,
            confirmRemoveSampleData: $confirmRemoveSampleData,
            modelContext: modelContext
        ))
    }
    #endif

    private var heightDisplayValue: String {
        guard profile.heightValue > 0 else { return "Not set" }
        if heightUnit == "in" {
            let totalInches = Int(round(profile.heightValue))
            let feet = max(0, totalInches / 12)
            let inches = max(0, min(11, totalInches % 12))
            return "\(feet)′ \(inches)″"
        }

        return String(format: "%.1f cm", profile.heightValue)
    }

    private var goalWeightDisplayValue: String {
        guard profile.targetWeight > 0 else { return "Not set" }
        let value = profile.targetWeight.formatted(
            .number.precision(.fractionLength(0...1))
        )
        return "\(value) \(weightUnit)"
    }

    // MARK: - Backup actions
    @State private var showImporter: Bool = false
    // Bind the share sheet to its file so the first presentation has content.
    @State private var exportURL: DataBackupService.ExportSnapshot? = nil
    @State private var includeCoachPhotosInBackup = true

    /// "Waiting for download" is the normal state on every launch until that
    /// launch's first iCloud check finishes, so it only signals a real risk of
    /// duplicates when this device has no history yet (a new or reinstalled app).
    private var importMayDuplicateCloudHistory: Bool {
        let controller = PersistenceController.shared
        guard controller.isCloudBacked, controller.cloudHistoryStatus.phase == .waitingForDownload else { return false }
        let local = ((try? modelContext.fetchCount(FetchDescriptor<WorkoutSession>())) ?? 0)
            + ((try? modelContext.fetchCount(FetchDescriptor<RunningSession>())) ?? 0)
            + ((try? modelContext.fetchCount(FetchDescriptor<WeightEntry>())) ?? 0)
        return local == 0
    }
    @State private var lastExportedBackupURL: URL? = nil
    @State private var showAlert: Bool = false
    @State private var alertMessage: String = ""
    @State private var confirmDeleteAll: Bool = false
    
    private var backgroundLocationStatusDescription: String {
        switch locationAuthorizationStatus {
        case .authorizedAlways:
            return "Location access: Always (ready for background tracking)."
        case .authorizedWhenInUse:
            return "Location access: While Using App (ready for background tracking)."
        case .denied:
            return "Location access denied. Enable Location permissions in Settings."
        case .restricted:
            return "Location access restricted by system policy."
        case .notDetermined:
            return "Location access not requested yet."
        @unknown default:
            return "Location access state is unknown."
        }
    }
    
    private func refreshLocationAuthorizationStatus() {
        locationAuthorizationStatus = locationManager.authorizationStatus
    }
    
    private func requestLocationIfNeeded() {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        refreshLocationAuthorizationStatus()
    }
    
    // MARK: - HealthKit Profile Loading
    private func loadProfileFromHealthKit() {
        Task { @MainActor in
            guard profile.isAvailable, !profile.needsUnitReview else { return }
            // Only load if values are not already set
            if profile.age == 0 {
                if let healthAge = try? HealthKitManager.shared.getAge() {
                    profile.age = healthAge
                }
            }
            
            if profile.sex.isEmpty {
                if let healthSex = try? HealthKitManager.shared.getBiologicalSex() {
                    profile.sex = healthSex
                }
            }
            
            if profile.heightValue == 0 {
                if let healthHeight = try? await HealthKitManager.shared.getHeight() {
                    guard profile.isAvailable, !profile.needsUnitReview, profile.heightValue == 0, !showHeightPicker else { return }
                    // healthHeight is in inches
                    if heightUnit == "cm" {
                        // Convert inches to cm
                        profile.heightValue = healthHeight * 2.54
                    } else {
                        // Keep as inches
                        profile.heightValue = healthHeight
                    }
                }
            }
        }
    }

    private func refreshHealthDataNow() {
        guard !isRefreshingHealthData else { return }
        let expectedPurgeGeneration =
            WearableWorkoutInboxService.localDataPurgeGeneration
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(
            expectedPurgeGeneration, context: modelContext
        ) else { return }
        isRefreshingHealthData = true

        Task { @MainActor in
            do {
                try ensureHealthImportIsCurrent(expectedPurgeGeneration)
                try await HealthKitManager.shared.requestAuthorization()
                try ensureHealthImportIsCurrent(expectedPurgeGeneration)

                let cardioResult = await CardioWorkoutInboxService.sync(
                    context: modelContext,
                    pageLimit: 100
                )
                if let errorMessage = cardioResult.errorMessage {
                    throw NSError(
                        domain: "CardioWorkoutInbox",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: errorMessage]
                    )
                }
                try ensureHealthImportIsCurrent(expectedPurgeGeneration)
                let weightsInserted = try await importWeightsFromHealth(
                    expectedPurgeGeneration: expectedPurgeGeneration
                )
                try ensureHealthImportIsCurrent(expectedPurgeGeneration)

                let now = Date().timeIntervalSince1970
                runsLastHealthImportAt = now
                weightLastHealthImportAt = now

                healthSyncResultMessage = "Cardio inbox: +\(cardioResult.inserted) ready to review. Weights: +\(weightsInserted) imported."
            } catch is CancellationError {
                isRefreshingHealthData = false
                return
            } catch {
                healthSyncResultMessage = "Health refresh failed: \(error.localizedDescription)"
            }

            isRefreshingHealthData = false
            showHealthSyncResult = true
        }
    }

    @MainActor
    private func ensureHealthImportIsCurrent(_ generation: Int) throws {
        guard WearableWorkoutInboxService
            .isCurrentLocalDataPurgeGeneration(generation, context: modelContext) else {
            throw CancellationError()
        }
    }

    @MainActor
    private func importWeightsFromHealth(
        expectedPurgeGeneration: Int
    ) async throws -> Int {
        if CoachPersistence.isLocal(modelContext) {
            try ensureHealthImportIsCurrent(expectedPurgeGeneration)
            return try await CoachWeightRepository.importHealth(context: modelContext, preferredUnit: weightUnit)
        }
        let history = try await HealthKitManager.shared.getWeightHistory()
        try ensureHealthImportIsCurrent(expectedPurgeGeneration)
        let existing = try modelContext.fetch(FetchDescriptor<WeightEntry>())
        var existingDays = Set(existing.map { Calendar.current.startOfDay(for: $0.date) })

        // Keep only the LATEST sample per day within the imported batch so an
        // evening correction wins over a morning weigh-in (getWeightHistory is oldest-first).
        let purgeCutoff =
            WearableWorkoutInboxService.localDataPurgeCutoffDate
        let latestPerDay = HealthKitManager.latestWeightSamplesPerDay(
            history.filter { item in
                purgeCutoff.map { item.date > $0 } ?? true
            }
        )

        var inserted = 0
        for item in latestPerDay {
            let day = Calendar.current.startOfDay(for: item.date)
            if existingDays.contains(day) { continue }

            let value: Double
            let unit: String
            if weightUnit == "kg" {
                value = item.weightInPounds / 2.20462
                unit = "kg"
            } else {
                value = item.weightInPounds
                unit = "lbs"
            }

            modelContext.insert(WeightEntry(date: item.date, weight: value, weightUnit: unit))
            existingDays.insert(day)
            inserted += 1
        }

        try ensureHealthImportIsCurrent(expectedPurgeGeneration)
        if inserted > 0 {
            try modelContext.save()
        }

        return inserted
    }

    private func exportTapped() {
        guard !isProcessingBackup else { return }
        isProcessingBackup = true
        Task { @MainActor in
            defer { isProcessingBackup = false }
            do {
                let snapshot = try await DataBackupService.exportSnapshot(context: modelContext, includePhotos: includeCoachPhotosInBackup)
                lastExportedBackupURL = snapshot.url
                exportURL = snapshot
            } catch {
                alertMessage = "Export failed: \(error.localizedDescription)"
                showAlert = true
            }
        }
    }

    private func importFrom(url: URL) {
        guard !isProcessingBackup else { return }
        isProcessingBackup = true
        Task { @MainActor in
            defer { isProcessingBackup = false }
            do {
                try await DataBackupService.import(from: url, context: modelContext)
                // A valid backup does not have to include an interrupted run.
                _ = await RunTracker.shared.restoreBackedUpRun(context: modelContext)
                PersistenceController.shared.reconcileExerciseLibraryIfNeeded(force: true)
                alertMessage = "Import complete"
                Haptics.playImpact(.light)
            } catch {
                alertMessage = "Import failed: \(error.localizedDescription)"
            }
            showAlert = true
        }
    }

    private func deduplicateAllData() {
        do {
            let modelContext = ModelContext(self.modelContext.container)
            modelContext.autosaveEnabled = false
            let duplicates = try DataBackupService.duplicateHistory(in: modelContext)
            duplicates.runs.forEach { modelContext.delete($0) }
            duplicates.weights.forEach { modelContext.delete($0) }
            duplicates.workouts.forEach { modelContext.delete($0) }
            let removedExercises = try PersistenceController.deduplicateExerciseDefinitions(in: modelContext)
            let totalRemoved = duplicates.runs.count + duplicates.weights.count + duplicates.workouts.count + removedExercises
            try modelContext.save()
            
            if totalRemoved == 0 {
                alertMessage = "No duplicates found"
            } else {
                alertMessage = "Removed \(totalRemoved) duplicate(s): \(duplicates.runs.count) runs, \(duplicates.weights.count) weights, \(duplicates.workouts.count) workouts, \(removedExercises) exercises"
            }
            showAlert = true
        } catch {
            alertMessage = "Failed to remove duplicates: \(error.localizedDescription)"
            showAlert = true
        }
    }

    // MARK: - Data deletion
    private func deleteAllLocal() {
        do {
            let failures = try deleteAllEntities()
            alertMessage = PersistenceController.shared.isCloudBacked
                ? "Current app history and app-owned photos have been removed from this device. iCloud deletions will sync when available. Retained recovery copies, Apple Health data, original library photos, and exported backups were kept."
                : "Current app history has been removed from this device. Retained recovery copies, existing iCloud records, Apple Health data, original library photos, and exported backups were kept."
            if !failures.isEmpty {
                alertMessage = "History was deleted, but some local data could not be removed (" + failures.joined(separator: ", ") + "). Retry Delete All Data to finish cleanup."
            }
            showAlert = true
        } catch {
            alertMessage = "Delete failed: \(error.localizedDescription)"
            showAlert = true
        }
    }

    private func deleteAllEntities() throws -> [String] {
        WearableWorkoutInboxService.prepareForLocalDataPurge()
        let deletedPlanIDs = try PersistenceSave.transaction(modelContext) {
            try markHistoryForDeletion()
        }
        WearableWorkoutInboxService.completeLocalDataPurge()
        CardioHealthAttemptStore.shared.clear()
        ReminderService.cancelAllRunningPlanReminders(planIDs: deletedPlanIDs)
        var failures = [String]()
        if CoachPersistence.isLocal(modelContext) {
            do { try CoachDeletionService.removeAssetsAfterPurge() }
            catch { failures.append("Coach files") }
            CoachRestNotifications.cancelAll()
            let center = UNUserNotificationCenter.current()
            center.getPendingNotificationRequests { requests in
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: requests.filter { $0.identifier.hasPrefix("coach.session.") }.map(\.identifier))
            }
            center.getDeliveredNotifications { delivered in
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix("coach.session.") })
            }
        }
        RunTracker.shared.pauseRun()
        RunTracker.shared.clearCurrentRun(resetActivityType: true)
        LiveActivityManager.shared.end()
        Task { await MapSearchService.shared.clearAll() }
        do { try ExerciseCatalogPreferencesStore.shared.clearAll() }
        catch { failures.append("exercise preferences") }
        return failures
    }

    private func markHistoryForDeletion() throws -> Set<UUID> {
        try CoachDeletionService.markAllForDeletion(context: modelContext)
        // Delete children first, then parents
        let logItems = try modelContext.fetch(FetchDescriptor<ExerciseLog>())
        logItems.forEach { modelContext.delete($0) }
        let runPlanSessions = try modelContext.fetch(FetchDescriptor<RunningPlanSession>())
        runPlanSessions.forEach { modelContext.delete($0) }
        let templateExercises = try modelContext.fetch(FetchDescriptor<TemplateExercise>())
        templateExercises.forEach { modelContext.delete($0) }
        let inboxItems = try modelContext.fetch(FetchDescriptor<HealthWorkoutInboxItem>())
        inboxItems.forEach { modelContext.delete($0) }
        let cardioInboxItems = try modelContext.fetch(FetchDescriptor<CardioWorkoutInboxItem>())
        cardioInboxItems.forEach { modelContext.delete($0) }

        let sessions = try modelContext.fetch(FetchDescriptor<WorkoutSession>())
        sessions.forEach { modelContext.delete($0) }
        let templates = try modelContext.fetch(FetchDescriptor<WorkoutTemplate>())
        templates.forEach { modelContext.delete($0) }
        let runPlans = try modelContext.fetch(FetchDescriptor<RunningPlan>())
        let planIDs = Set(runPlans.map(\.id))
        runPlans.forEach { modelContext.delete($0) }
        let conversations = try modelContext.fetch(FetchDescriptor<AIConversation>())
        conversations.forEach { modelContext.delete($0) }

        // Keep preloaded library exercises; only delete user-defined
        let defs = try modelContext.fetch(FetchDescriptor<ExerciseDefinition>())
        defs.filter { $0.isUserDefined }.forEach { modelContext.delete($0) }
        let runs = try modelContext.fetch(FetchDescriptor<RunningSession>())
        runs.forEach { modelContext.delete($0) }
        let weights = try modelContext.fetch(FetchDescriptor<WeightEntry>())
        weights.forEach { modelContext.delete($0) }
        return planIDs
    }
}

#if DEBUG
private struct DebugSampleDataAlerts: ViewModifier {
    @Binding var confirmAddSampleData: Bool
    @Binding var confirmRemoveSampleData: Bool
    @State private var removalFailed = false
    let modelContext: ModelContext

    func body(content: Content) -> some View {
        content
            .alert("Add Sample Data?", isPresented: $confirmAddSampleData) {
                Button("Cancel", role: .cancel) {}
                Button("Add Data") {
                    DebugDataGenerator.generateSampleData(context: modelContext)
                }
            } message: {
                Text("This will add 1 month of realistic sample data including workouts and cardio sessions (no weight entries).")
            }
            .alert("Couldn’t remove sample data", isPresented: $removalFailed) { Button("OK", role: .cancel) {} }
            .alert("Remove Sample Data?", isPresented: $confirmRemoveSampleData) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    do { try DebugDataGenerator.removeSampleData(context: modelContext) }
                    catch { removalFailed = true }
                }
            } message: {
                Text("This will remove only the sample data that was added via 'Add Sample Data'. Your real data will not be affected.")
            }
    }
}
#endif

private struct LazySettingsDestination<Content: View>: View {
    let content: () -> Content

    var body: some View {
        content()
    }
}

// MARK: - Unit conversion helpers
extension SettingsView {
    private func applyMeasurementSystemChange(_ system: String) throws {
        let weight = system == "imperial" ? "lbs" : "kg"
        let distance = system == "imperial" ? "mi" : "km"
        let logs = try modelContext.fetch(FetchDescriptor<ExerciseLog>())
        let weights = try modelContext.fetch(FetchDescriptor<WeightEntry>())
        let runs = try modelContext.fetch(FetchDescriptor<RunningSession>())
        for log in logs { WorkoutWeightUnitConversion.convert(log, to: weight) }
        for entry in weights where ["lb", "lbs", "kg"].contains(entry.weightUnit) && entry.weightUnit != weight {
            entry.weight = UnitConverter.weight(entry.weight, from: entry.weightUnit, to: weight)
            entry.weightUnit = weight
        }
        for run in runs where ["mi", "km", "m"].contains(run.distanceUnit) && run.distanceUnit != distance {
            run.distance = UnitConverter.distance(run.distance, from: run.distanceUnit, to: distance)
            run.distanceUnit = distance
        }
    }

    // MARK: - Height Picker
    private struct GoalWeightPickerSheet: View {
        let weightUnit: String
        @Binding var targetWeight: Double
        @Environment(\.dismiss) private var dismiss
        @State private var wholeValue: Int = 180
        @State private var decimalValue: Int = 0

        private var allowedWholeValues: ClosedRange<Int> {
            weightUnit == "kg" ? 25...320 : 55...700
        }

        var body: some View {
            NavigationStack {
                HStack(spacing: 0) {
                    Picker("Weight", selection: $wholeValue) {
                        ForEach(allowedWholeValues, id: \.self) { value in
                            Text("\(value) \(weightUnit)").tag(value)
                        }
                    }
                    .pickerStyle(.wheel)

                    Picker("Decimal", selection: $decimalValue) {
                        ForEach(0...9, id: \.self) { value in
                            Text(".\(value)").tag(value)
                        }
                    }
                    .pickerStyle(.wheel)
                }
                .frame(height: 220)
                .onAppear(perform: loadValue)
                .navigationTitle("Goal Weight")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { applyValue(); dismiss() }
                    }
                }
            }
        }

        private func loadValue() {
            let fallback = weightUnit == "kg" ? 82.0 : 180.0
            let rawValue = targetWeight > 0 ? targetWeight : fallback
            let lower = Double(allowedWholeValues.lowerBound)
            let upper = Double(allowedWholeValues.upperBound) + 0.9
            let clamped = min(max(rawValue, lower), upper)
            let rounded = (clamped * 10).rounded() / 10
            let wholePart = Int(floor(rounded))
            wholeValue = min(
                max(wholePart, allowedWholeValues.lowerBound),
                allowedWholeValues.upperBound
            )
            decimalValue = min(
                max(
                    Int(
                        ((rounded - Double(wholeValue)) * 10)
                            .rounded()
                    ),
                    0
                ),
                9
            )
        }

        private func applyValue() {
            targetWeight =
                Double(wholeValue) + (Double(decimalValue) / 10)
        }
    }

    private struct HeightPickerSheet: View {
        @Binding var heightUnit: String
        @Binding var heightValue: Double
        @Environment(\.dismiss) private var dismiss
        @State private var feet: Int = 5
        @State private var inches: Int = 9
        @State private var cmInt: Int = 175
        @State private var cmDec: Int = 0
        var body: some View {
            NavigationStack {
                VStack(spacing: 0) {
                    if heightUnit == "in" {
                        HeightPickerWheels.imperial(feet: $feet, inches: $inches)
                            .frame(height: 200)
                            .onAppear(perform: loadImperial)
                    } else {
                        HeightPickerWheels.metric(centimeters: $cmInt, tenths: $cmDec, decimalLabel: "Decimal")
                            .frame(height: 200)
                            .onAppear(perform: loadMetric)
                    }
                    Spacer(minLength: 0)
                }
                .navigationTitle("Height")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Save") {
                    if heightUnit == "in" { applyImperial() } else { applyMetric() }
                    dismiss()
                } } }
            }
        }
        private func loadImperial() {
            let storedHeight = heightValue > 0 ? heightValue : 68.0
            let f = Int(floor(storedHeight / 12.0))
            let i = Int(round(storedHeight - Double(f) * 12.0))
            feet = max(3, min(8, f)); inches = max(0, min(11, i))
        }
        private func applyImperial() { heightValue = Double(max(0, feet)) * 12.0 + Double(max(0, min(11, inches))) }
        private func loadMetric() {
            let v = heightValue > 0 ? heightValue : 175.0
            cmInt = Int(floor(v)); cmDec = min(9, max(0, Int(round((v - floor(v)) * 10))))
        }
        private func applyMetric() { heightValue = Double(cmInt) + Double(cmDec) / 10.0 }
    }
}
