import SwiftUI
import GameKit
import SwiftData
import CoreData

struct ContentView: View {
    let persistenceController = PersistenceController.shared // Need access to this
    private let launchConfiguration = AppLaunchConfiguration.current
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("didShowTutorial") private var didShowTutorial: Bool = false
    @AppStorage("didCompleteProfileSetup") private var didCompleteProfileSetup: Bool = false
    @State private var showTutorial: Bool = false
    @State private var showRecoveredRun = false
    @AppStorage("measurementSystem") private var measurementSystem: String = "imperial"
    @AppStorage("weightUnit") private var weightUnit: String = "lbs"
    @AppStorage("distanceUnit") private var distanceUnit: String = "mi"
    @AppStorage("heightUnit") private var heightUnit: String = "in"
    @AppStorage(AppTheme.storageKey) private var appTheme: AppThemeOption = .appDefault
    @State private var selectedTab = AppLaunchConfiguration.current.initialTabSelection
    @Binding var importedWorkout: SharedWorkoutSession?
    @Binding var importedCoachProgram: CoachImportRequest?
    @StateObject private var workoutSaveRecoveries = WorkoutSaveRecoveryStore.shared
    @State private var presentedWorkoutRecoveryID: UUID?
    @State private var showWorkoutRecoveries = false
    @State private var restoreError: String?
    @State private var showingRetainedCopies = false
    

    var body: some View {
        Group {
            if persistenceController.isPreparingStorage {
                VStack(spacing: 16) {
                    ProgressView()
                    if persistenceController.isRecoveringRetainedHistory {
                        Text("Recovering saved history…")
                        Text("Your retained files are being checked and copied before history opens.")
                            .font(.subheadline).multilineTextAlignment(.center)
                    } else {
                        Text(persistenceController.isContinuingLocally ? "Opening local history…" : "Checking requested iCloud recovery…")
                        Text("Your saved history stays on this device. You can skip the cloud check and continue locally.")
                            .font(.subheadline).multilineTextAlignment(.center)
                        Button("Continue Without iCloud Check") { persistenceController.continueWithoutCloudCheck() }
                            .disabled(persistenceController.isContinuingLocally)
                            .accessibilityIdentifier("storage.skipCloudCheck")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.backgroundColor)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("storage.preparing")
            } else {
            #if DEBUG
            if launchConfiguration.usesIsolatedStore && launchConfiguration.fixtureName == "recovery_lifecycle" {
                RecoveryLifecycleAcceptanceView()
            } else if launchConfiguration.usesIsolatedStore && launchConfiguration.fixtureName == "profile_reinstall_checks" {
                profileReinstallProbe
            } else if launchConfiguration.isUITest && ["user_record_map_probe", "active_record_map_probe"].contains(launchConfiguration.fixtureName ?? "") {
                ActualHistoryCloudVerificationView()
            } else if ProcessInfo.processInfo.environment["PP_USER_CLOUD_VERIFY"] == "1", persistenceController.storageError == nil {
                ActualHistoryCloudVerificationView()
            } else if let runID = launchConfiguration.liveCloudRunID {
                LiveCloudSyncVerificationView(runID: runID, phase: launchConfiguration.liveCloudPhase)
            } else if launchConfiguration.isUITest && launchConfiguration.fixtureName == "user_history_restore_checks" {
                UserHistoryRestorationVerificationView()
            } else if launchConfiguration.usesIsolatedStore && ["storage_integration_checks", "icloud_restoration_checks"].contains(launchConfiguration.fixtureName ?? "") {
                StorageIntegrationAcceptanceView()
            } else if let error = persistenceController.storageError {
                storageRecovery(error)
            } else {
                mainContent
            }
            #else
            if let error = persistenceController.storageError {
                storageRecovery(error)
            } else {
                mainContent
            }
            #endif
            }
        }
        .alert("Couldn’t Save iCloud Cancellation", isPresented: Binding(
            get: { persistenceController.cloudCancellationError != nil },
            set: { if !$0 { persistenceController.cloudCancellationError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(persistenceController.cloudCancellationError ?? "")
        }
        .task { await persistenceController.prepareStorageIfNeeded() }
    }

    #if DEBUG
    @ViewBuilder private var profileReinstallProbe: some View {
        #if targetEnvironment(simulator)
        UserProfileReinstallAcceptanceView()
        #else
        Text("Profile lifecycle verification is Simulator-only.")
        #endif
    }
    #endif

    private func storageRecovery(_ error: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.largeTitle)
                Text("Some history is unavailable").font(.title.bold())
                Text("Your saved files have been kept. Retry recovery after unlocking your device, or review a retained copy before choosing separate history for new entries.")
                Button("Retry History Recovery") { Task { await persistenceController.retryHistoryRecovery() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("storage.retryRecovery")
                if !persistenceController.retainedHistoryCandidates.isEmpty {
                    Button("Review Saved History") { showingRetainedCopies = true }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("storage.reviewCopies")
                }
                Button("Continue with New Local History") { Task { await persistenceController.continueWithNewLocalHistory() } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("storage.continueLocal")
                DisclosureGroup("Recovery details") { Text(error).font(.caption) }
                Text("Keep the app installed to retain both histories. Export a backup before recovering or combining older records.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AppTheme.backgroundColor)
        .preferredColorScheme(appTheme.preferredColorScheme)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storage.recovery")
        .sheet(isPresented: $showingRetainedCopies) {
            RetainedHistoryReviewView(controller: persistenceController)
        }
    }

    // Do not construct normal views or start their import/recovery tasks while
    // storage is unavailable. A visual overlay does not fence background work.
    private var mainContent: some View {
        TabView(selection: $selectedTab) {
            // Tab content closures let SwiftUI construct each navigation stack on demand.
            Tab("Home", systemImage: "house.fill", value: 0) {
                NavigationStack {
                    HomeView()
                        .safeAreaInset(edge: .top) {
                            VStack(spacing: 0) {
                                if persistenceController.cloudHistoryStatus.isEnabled,
                                   persistenceController.cloudHistoryStatus.phase != .importConfirmed {
                                    CloudHistoryStatusBanner(controller: persistenceController)
                                }
                                if let restoreError {
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading) {
                                            Text("A history restore needs attention").font(.subheadline.bold())
                                            Text(restoreError).font(.caption)
                                            Text("You can continue using your available history.").font(.caption)
                                        }
                                        Button("Dismiss") { self.restoreError = nil }
                                            .accessibilityIdentifier("history.restore.dismiss")
                                    }
                                    .padding(12).background(.regularMaterial)
                                    .accessibilityIdentifier("history.restore.notice")
                                }
                            }
                        }
                }
                .healthSaveNotice()
            }

            Tab("Workouts", systemImage: "figure.strengthtraining.traditional", value: 1) {
                NavigationStack { WorkoutLogView() }.healthSaveNotice()
            }

            Tab("Coach", systemImage: "sparkles.rectangle.stack.fill", value: 2) {
                NavigationStack { CoachHomeView() }.healthSaveNotice()
            }

            Tab("Runs", systemImage: "figure.run", value: 3) {
                NavigationStack { RunLogView() }.healthSaveNotice()
            }

            Tab("Weight", systemImage: "scalemass.fill", value: 4) {
                NavigationStack { WeightLogView() }.healthSaveNotice()
            }
        }
        #if DEBUG
        .overlay(alignment: .top) {
            if launchConfiguration.isUITest && launchConfiguration.fixtureName == "optimization_checks" {
                OptimizationRegressionChecksView()
            }
            if launchConfiguration.isUITest && launchConfiguration.fixtureName == "coach_checks" {
                CoachRegressionChecksView()
            }
            if launchConfiguration.isUITest && launchConfiguration.fixtureName == "coach_calendar_checks" {
                CoachCalendarRegressionChecksView()
            }
            #if targetEnvironment(simulator)
            if launchConfiguration.usesNaturalProfileForTesting {
                Text(UserProfileStore.shared.naturalProfileTestStatus)
                    .font(.caption2)
                    .accessibilityIdentifier("readiness.syntheticProfile")
                    .allowsHitTesting(false)
            }
            #endif
        }
        #endif
        .background(AppTheme.backgroundColor.ignoresSafeArea())
        .tint(AppTheme.accentColor)
        .preferredColorScheme(appTheme.preferredColorScheme)
        .toolbarBackground(AppTheme.backgroundColor, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbarColorScheme(AppTheme.preferredColorScheme, for: .tabBar)
        .id(persistenceController.storageGeneration)
        .onReceive(NotificationCenter.default.publisher(for: WorkoutSaveRecovery.notification)) { notification in
            if let recovery = notification.object as? WorkoutSaveRecovery {
                if !showWorkoutRecoveries { presentedWorkoutRecoveryID = recovery.id }
            }
        }
        .overlay(alignment: .top) {
            if let watchBanner = WatchConnectivityManager.shared.recentImportedBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "applewatch.radiowaves.left.and.right")
                        .foregroundStyle(AppTheme.accentColor)
                    Text(watchBanner)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") {
                        WatchConnectivityManager.shared.dismissImportBanner()
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .accessibilityIdentifier("watch.sync.banner")
                .task(id: watchBanner) {
                    try? await Task.sleep(for: .seconds(5))
                    if WatchConnectivityManager.shared.recentImportedBannerMessage == watchBanner {
                        WatchConnectivityManager.shared.dismissImportBanner()
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !workoutSaveRecoveries.pending.isEmpty {
                Button {
                    showWorkoutRecoveries = true
                } label: {
                    Label("Retry unsaved workouts (\(workoutSaveRecoveries.pending.count))", systemImage: "arrow.clockwise.circle")
                        .frame(maxWidth: .infinity)
                        .padding(10)
                }
                .background(.regularMaterial)
                .accessibilityIdentifier("workout.saveRecovery")
            }
        }
        .sheet(isPresented: $showWorkoutRecoveries) {
            NavigationStack {
                List(workoutSaveRecoveries.pending) { recovery in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(recovery.title.isEmpty ? "Workout" : recovery.title).font(.headline)
                        Text(recovery.message).font(.caption)
                        Button("Retry Save") { workoutSaveRecoveries.retry(id: recovery.id) }
                    }
                }
                .navigationTitle("Unsaved Workouts")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showWorkoutRecoveries = false }
                    }
                }
            }
        }
        .alert("Workout Save Failed", isPresented: Binding(
            get: { presentedWorkoutRecoveryID != nil },
            set: { if !$0 { presentedWorkoutRecoveryID = nil } }
        )) {
            Button("Retry") {
                if let id = presentedWorkoutRecoveryID { workoutSaveRecoveries.retry(id: id) }
            }
            Button("Later", role: .cancel) { presentedWorkoutRecoveryID = nil }
        } message: {
            Text((workoutSaveRecoveries.recovery(id: presentedWorkoutRecoveryID)?.message ?? "") + " Your draft remains available under Retry unsaved workouts. Retry before closing the app.")
        }
        // Saves and iCloud imports post this in bursts, especially on resume.
        // One check after the burst settles does the same upkeep.
        .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
            .debounce(for: .seconds(2), scheduler: RunLoop.main)) { _ in
            persistenceController.reconcileExerciseLibraryIfNeeded()
        }
        .task {
            // Let the first frame draw before library and plan maintenance.
            await Task.yield()
            runLaunchMaintenance()
            if persistenceController.isCoachLocal {
                do {
                    try CoachRepository(context: persistenceController.container.mainContext).recoverPhotoImports()
                    try await DataBackupService.resumePendingRestores(context: persistenceController.container.mainContext)
                }
                catch { restoreError = error.localizedDescription }
            }
            showRecoveredRun = await RunTracker.shared.restoreInterruptedRun(context: persistenceController.container.mainContext)
            WatchConnectivityManager.shared.activateIfNeeded()
            _ = WatchConnectivityManager.shared.drainPendingImportsIfReady()
            WatchConnectivityManager.shared.pushCompanionContextIfReady()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { RunTracker.shared.checkpointRun(force: true) }
        }
        .alert("Recovered unfinished activity", isPresented: $showRecoveredRun) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Your activity was recovered and is paused. Resume or save it from Home or Runs. Time while the app was unavailable hasn't been counted.")
        }
        .onAppear {
            AppTheme.applyGlobalTheme()
            reconcileLiveActivities()
            if !launchConfiguration.shouldSkipAutomationSideEffects {
                HealthKitManager.shared.startWorkoutChangeObservationIfNeeded()
                AIProviderManager.cleanUpLegacyOpenRouterArtifacts()
                DataBackupService.removeStaleExportFiles()
            }
            let userProfile = UserProfileStore.shared
            userProfile.retryLoadingIfUnavailable()
            userProfile.restoreUnitPreferences()
            if launchConfiguration.shouldShowOnboardingForTesting {
                didCompleteProfileSetup = false
                didShowTutorial = false
                showTutorial = true
            } else if launchConfiguration.shouldSkipAutomationSideEffects
                && !launchConfiguration.usesNaturalProfileForTesting {
                didCompleteProfileSetup = true
                didShowTutorial = true
                showTutorial = false
            } else {
                let hasProfileData = userProfile.hasBasicProfile
                if !userProfile.isAvailable {
                    showTutorial = false
                } else if !didCompleteProfileSetup && !hasProfileData {
                    showTutorial = true
                } else {
                    didCompleteProfileSetup = true
                    didShowTutorial = true

                }
            }
            
            if !launchConfiguration.shouldSkipAutomationSideEffects {
                ReminderService.scheduleIfEnabled()
            }

            if userProfile.isAvailable {
                // Read the restored preference immediately; AppStorage may still
                // hold its registered fallback during this first render.
                let restoredSystem = UserDefaults.standard.string(forKey: "measurementSystem") ?? measurementSystem
                measurementSystem = restoredSystem
                if restoredSystem == "imperial" {
                    if weightUnit != "lbs" { weightUnit = "lbs" }
                    if distanceUnit != "mi" { distanceUnit = "mi" }
                    if heightUnit != "in" { heightUnit = "in" }
                } else {
                    if weightUnit != "kg" { weightUnit = "kg" }
                    if distanceUnit != "km" { distanceUnit = "km" }
                    if heightUnit != "cm" { heightUnit = "cm" }
                }
            }

            GKAccessPoint.shared.isActive = false
        }
        .onChange(of: appTheme) { _, _ in
            AppTheme.applyGlobalTheme()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            reconcileLiveActivities()
            TrainingPlanService.shared.reconcileTrackedRuns(
                context: persistenceController.container.mainContext
            )
            WatchConnectivityManager.shared.activateIfNeeded()
            _ = WatchConnectivityManager.shared.drainPendingImportsIfReady()
            WatchConnectivityManager.shared.pushCompanionContextIfReady()
        }
        .onChange(of: weightUnit) { _, _ in
            WatchConnectivityManager.shared.pushCompanionContextIfReady(force: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            LiveActivityManager.shared.end()
        }
        .sheet(isPresented: $showTutorial) {
            TutorialView(onFinish: {
                finishOnboarding()
            })
            .interactiveDismissDisabled()
        }

        .sheet(item: $importedWorkout) { session in
            WorkoutImportView(sharedSession: session)
        }
        .sheet(item: $importedCoachProgram) { request in
            NavigationStack {
                CoachPlanImportView(text: request.text)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { importedCoachProgram = nil } } }
            }
        }
        .modelContainer(persistenceController.container)
    }
}

extension ContentView {
    private var hasRecoverableRun: Bool {
        let tracker = RunTracker.shared
        return tracker.isRunning || (tracker.duration > 0 && tracker.startDate != nil)
    }

    /// Idempotent library, plan and fixture upkeep, run once per storage
    /// generation after the first frame.
    @MainActor
    private func runLaunchMaintenance() {
        let context = persistenceController.container.mainContext
        persistenceController.reconcileExerciseLibraryIfNeeded()
        TrainingPlanService.shared.syncRunningPlans(context: context)
        #if DEBUG
        DebugDataGenerator.hideLegacySampleMarkers(context: context)
        if let fixtureName = launchConfiguration.fixtureName {
            DebugDataGenerator.generateUITestFixture(named: fixtureName, context: context)
        }
        #endif
        Task { @MainActor in
            do {
                try await TemplateSeeder.shared.seedBuiltInTemplates(context: context)
            } catch {
                print("❌ Failed to seed built-in templates: \(error)")
            }
        }
    }

    private func reconcileLiveActivities() {
        guard !launchConfiguration.shouldSkipAutomationSideEffects else { return }
        LiveActivityManager.shared.reconcileActivities(hasRecoverableRun: hasRecoverableRun)
    }

    @MainActor
    private func finishOnboarding() {
        didShowTutorial = true
        didCompleteProfileSetup = true
        showTutorial = false
    }

}

#Preview {
    ContentView(importedWorkout: .constant(nil), importedCoachProgram: .constant(nil))
        // Provide a container specifically for the preview
        .modelContainer(PersistenceController.preview.container)
} 
