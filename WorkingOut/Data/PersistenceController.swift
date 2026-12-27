import SwiftUI
import SwiftData
import CryptoKit
import CoreData
import CloudKit

@MainActor
@Observable
class PersistenceController {
    enum CloudKitMode {
        case automatic
        case none
    }

    static let shared: PersistenceController = {
        let launchConfiguration = AppLaunchConfiguration.current
        if launchConfiguration.usesIsolatedStore {
            #if DEBUG
            if ["unavailable_history", "unavailable_recovered_history", "unavailable_continued_history"].contains(launchConfiguration.fixtureName ?? "") {
                return PersistenceController(unavailableHistoryFixtureReset: launchConfiguration.shouldResetState,
                    fixture: launchConfiguration.fixtureName)
            }
            if ["recoverable_history", "reviewable_history"].contains(launchConfiguration.fixtureName ?? "") {
                return PersistenceController(retainedHistoryFixtureReset: launchConfiguration.shouldResetState,
                    reviewRequired: launchConfiguration.fixtureName == "reviewable_history")
            }
            let controller: PersistenceController
            if ProcessInfo.processInfo.environment["UITEST_COACH_DISK"] == "1" {
                controller = PersistenceController(isolatedUITestReset: launchConfiguration.shouldResetState)
            } else {
                controller = PersistenceController(inMemory: true, cloudKitMode: .none)
            }
            controller.configureCloudStatusFixture()
            return controller
            #else
            return PersistenceController(inMemory: true, cloudKitMode: .none)
            #endif
        }
        return PersistenceController()
    }()
    
    static var preview: PersistenceController = {
        let controller = PersistenceController(inMemory: true, cloudKitMode: .none)
        let context = controller.container.mainContext
        
        try? ExerciseLibrary.populateInitialExercises(context: context)
        
        let weightEntry = WeightEntry(date: Date(), weight: 185.0, weightUnit: "lbs")
        context.insert(weightEntry)
        
        let run = RunningSession(date: Date().addingTimeInterval(-86400), // Yesterday
                                 distance: 5.0,
                                 distanceUnit: "km",
                                 duration: 1800, // 30 minutes
                                 locations: Data()) // Empty location data for preview
        context.insert(run)
        
        let workout = WorkoutSession(date: Date().addingTimeInterval(-172800)) // Day before yesterday
        context.insert(workout)
        
        do {
            try context.save()
        } catch {
            print("Failed to save preview context: \(error)")
        }
        
        return controller
    }()
    
    private(set) var container: ModelContainer
    private(set) var isCloudBacked: Bool = false
    private(set) var isCoachLocal: Bool = false
    private(set) var storageError: String?
    private(set) var storageGeneration = UUID()
    private(set) var isPreparingStorage = false
    private(set) var isContinuingLocally = false
    var cloudCancellationError: String?
    private(set) var isUsingContinuedHistory = false
    private(set) var isUsingRecoveredHistory = false
    private(set) var isRecoveringRetainedHistory = false
    private(set) var retainedHistoryCandidates: [RetainedHistoryRecovery.Candidate] = []
    private(set) var cloudHistoryStatus = CloudHistorySyncState()
    private(set) var isCheckingCloudAccount = false
    private(set) var cloudRestoreReview: CloudHistoryRestoreReview?
    private(set) var cloudRestoreScheduled = false
    private(set) var cloudReviewRequested = false
    private(set) var needsLegacyMigration = false
    private(set) var isMigratingHistory = false
    private var storageRoot = CoachLocalOwnership.root
    private var retainedLegacyStore: URL?
    private var recoveryCloudMode: CloudKitMode = .none
    private var deferredLegacyStore: URL?
    private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var cloudPreflight: (URL) async throws -> CloudHistoryMissingRecordRepair.Report = {
        try await CloudHistoryMissingRecordRepair.preflight(legacyURL: $0)
    }
    @ObservationIgnored private var cloudEventObserver: CloudHistoryEventObserver?

    nonisolated static var legacyModelTypes: [any PersistentModel.Type] {
        [ExerciseDefinition.self, WorkoutSession.self, ExerciseLog.self,
         RunningSession.self, RunningPlan.self, RunningPlanSession.self,
         TrainingPlan.self, PlannedSession.self, WeightEntry.self,
         AIConversation.self, WorkoutTemplate.self, TemplateExercise.self,
         HealthWorkoutInboxItem.self, CardioWorkoutInboxItem.self]
    }

    static var coachSchema: Schema { Schema(legacyModelTypes + CoachPersistence.modelTypes) }

    static var addedLocalSchemaTables: Set<String> {
        Set((legacyModelTypes + CoachPersistence.modelTypes).map { "Z" + String(describing: $0).uppercased() })
    }

    #if DEBUG
    init(sourceStoreForRegression: ModelContainer) {
        precondition(AppLaunchConfiguration.current.isUITest)
        container = sourceStoreForRegression
    }

    func adoptForStorageRegression(destination: URL, select: (URL, URL) throws -> Void) async throws {
        precondition(AppLaunchConfiguration.current.isUITest)
        try await adoptLocalOwnership(prepareDestination: {
            try CoachLocalOwnership.prepareDirectory(destination.deletingLastPathComponent())
            return destination
        }, select: select)
    }

    private init(isolatedUITestReset: Bool) {
        // A fixed, app-owned test directory lets lifecycle tests reopen synthetic
        // history without ever selecting or clearing the normal application store.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UITestCoachHistory", isDirectory: true)
        do {
            if isolatedUITestReset, FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            try CoachLocalOwnership.prepareDirectory(directory)
            container = try Self.makeLocalContainer(url: directory.appendingPathComponent("test.store"))
            isCoachLocal = true
        } catch { fatalError("Could not initialize disposable lifecycle-test storage: \(error)") }
    }
    #endif

    private static func makeLocalContainer(url: URL? = nil, inMemory: Bool = false) throws -> ModelContainer {
        let schema = coachSchema
        // The split Coach store uses a narrower named configuration. Sharing its name
        // can route full-history inserts to a store without the corresponding entity.
        let configuration: ModelConfiguration
        if let url {
            configuration = ModelConfiguration(CoachPersistence.recoveredConfigurationName, schema: schema, url: url,
                                               cloudKitDatabase: .none)
        } else {
            configuration = ModelConfiguration(CoachPersistence.recoveredConfigurationName, schema: schema,
                                               isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        }
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func openSelectedLocalContainer(_ url: URL) throws -> ModelContainer {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CoachLocalOwnership.migrationError("The selected local history is missing. No stale source has been substituted.")
        }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
            throw CoachLocalOwnership.migrationError("The selected local history is not a regular storage file.")
        }
        return try makeLocalContainer(url: url)
    }
    
    /// Use the same legacy store and CloudKit discovery as pre-2.5 releases.
    /// Coach's additional records stay in their own local configuration.
    convenience init(inMemory: Bool = false, cloudKitMode: CloudKitMode = .automatic) {
        let legacy = ModelConfiguration(schema: Schema(Self.legacyModelTypes), cloudKitDatabase: .none).url
        self.init(restoringCloudKit: cloudKitMode, inMemory: inMemory, legacyStore: legacy)
    }

    init(restoringCloudKit mode: CloudKitMode, inMemory: Bool, legacyStore: URL,
         ownershipRoot: URL = CoachLocalOwnership.root) {
        storageRoot = ownershipRoot
        retainedLegacyStore = legacyStore
        recoveryCloudMode = mode
        do {
            if inMemory {
                container = try Self.makeLocalContainer(inMemory: true)
                isCoachLocal = true
                return
            }
            if let recovered = try RetainedHistoryRecovery.openSelected(root: ownershipRoot) {
                container = recovered.container
                useRecoveredHistory(recovered.notice, assetStoreURL: recovered.assetStoreURL)
                return
            }
            if let continued = try LocalHistoryContinuation.selectedStoreURL(root: ownershipRoot) {
                container = try Self.openSelectedLocalContainer(continued)
                isCoachLocal = true
                useContinuedHistory(at: continued)
                return
            }
            let verified = mode == .automatic && CloudHistoryMissingRecordRepair.isEnabledForLaunch
                && CloudSyncRestoration.isReady(legacyURL: legacyStore, ownershipRoot: ownershipRoot)
                ? CloudHistoryMissingRecordRepair.verifiedLocally(legacyURL: legacyStore) : nil
            let startup = Self.cloudHistoryStartupGate(automatic: mode == .automatic,
                repairEnabled: CloudHistoryMissingRecordRepair.isEnabledForLaunch,
                legacyURL: legacyStore, ownershipRoot: ownershipRoot,
                preflightRequested: mode == .automatic
                    && ((try? CloudHistoryRestorePlanStore(directory: ownershipRoot.appendingPathComponent("CloudHistoryRepair")).preflightIsRequested()) ?? false))
            // Routine launches open available history without a network preflight.
            if startup.defersPreparation {
                container = try Self.makeLocalContainer(inMemory: true)
                deferredLegacyStore = legacyStore
                isPreparingStorage = true
                cloudHistoryStatus.prepare()
                return
            }
            let coachURL = try CloudSyncRestoration.prepare(legacyURL: legacyStore,
                                                          ownershipRoot: ownershipRoot)
            let opened = try Self.openCloudHistory(mode: mode) { requestedMode in
                try CloudSyncRestoration.makeContainer(legacyURL: legacyStore, coachURL: coachURL, cloudKitMode: requestedMode)
            }
            container = opened.container
            isCloudBacked = opened.isCloudBacked
            isCoachLocal = true
            if mode == .automatic {
                beginCloudMonitoring()
                finishCloudMonitoring(legacyURL: legacyStore, report: verified?.report,
                                      startupNotice: startup.notice, previousVerificationAt: verified?.verifiedAt)
                if let fingerprint = verified?.accountFingerprint {
                    let store = legacyStore
                    Task { @MainActor [weak self] in
                        guard let matches = await CloudHistoryMissingRecordRepair.accountMatchesVerifiedFingerprint(fingerprint) else { return }
                        guard !matches else { return }
                        CloudHistoryMissingRecordRepair.markRepairRequired(legacyURL: store)
                        self?.cloudHistoryStatus.noteDifferentAccount()
                    }
                }
            }
        } catch {
            do { container = try Self.makeLocalContainer(inMemory: true) }
            catch { fatalError("Could not initialize storage recovery screen: \(error)") }
            storageError = error.localizedDescription
            isPreparingStorage = true
            isRecoveringRetainedHistory = true
        }
    }

    /// Recovery retries read surviving active stores, leaving their originals
    /// untouched. Older or ambiguous copies require the user's explicit choice.
    @discardableResult
    private func recoverRetainedHistory() async -> Bool {
        guard let legacy = retainedLegacyStore else { return false }
        do {
            let recovered: RetainedHistoryRecovery.Opened?
            if let selected = try RetainedHistoryRecovery.openSelected(root: storageRoot) {
                recovered = selected
            } else if let continued = try LocalHistoryContinuation.selectedStoreURL(root: storageRoot) {
                replaceWithContinuedHistory(try Self.openSelectedLocalContainer(continued), at: continued)
                return true
            } else {
                recovered = try await RetainedHistoryRecovery.recoverAutomatically(legacy: legacy, root: storageRoot)
            }
            if let recovered {
                replaceWithRecoveredHistory(recovered)
                return true
            }
        } catch {
            storageError = "Saved history could not finish opening. Unlock your device, check available storage, and retry recovery. " + error.localizedDescription
        }
        retainedHistoryCandidates = RetainedHistoryRecovery.candidates(legacy: legacy, root: storageRoot)
        return false
    }

    func retryHistoryRecovery() async {
        guard storageError != nil, !isPreparingStorage, let legacy = retainedLegacyStore else { return }
        isPreparingStorage = true
        isRecoveringRetainedHistory = true
        defer { isPreparingStorage = false; isRecoveringRetainedHistory = false }
        let manager = FileManager.default
        let hasLocalSelection = ["RecoveredHistory/selection.json", "ContinuedHistory/selection.json"]
            .contains { manager.fileExists(atPath: storageRoot.appendingPathComponent($0).path) }
        if !hasLocalSelection {
            let preflightRequested = recoveryCloudMode == .automatic
                && ((try? CloudHistoryRestorePlanStore(directory: storageRoot.appendingPathComponent("CloudHistoryRepair")).preflightIsRequested()) ?? false)
            let gate = Self.cloudHistoryStartupGate(automatic: recoveryCloudMode == .automatic,
                repairEnabled: CloudHistoryMissingRecordRepair.isEnabledForLaunch,
                legacyURL: legacy, ownershipRoot: storageRoot, preflightRequested: preflightRequested)
            if gate.defersPreparation {
                deferredLegacyStore = legacy
                isRecoveringRetainedHistory = false
                startupTask = nil
                await prepareStorageIfNeeded()
                return
            }
            do {
                let coach = try CloudSyncRestoration.prepare(legacyURL: legacy, ownershipRoot: storageRoot)
                let opened = try Self.openCloudHistory(mode: recoveryCloudMode) { mode in
                    try CloudSyncRestoration.makeContainer(legacyURL: legacy, coachURL: coach, cloudKitMode: mode)
                }
                let placeholder = container
                container = opened.container
                WearableWorkoutInboxService.retireLocalStore(placeholder)
                isCloudBacked = opened.isCloudBacked
                isCoachLocal = true
                storageError = nil
                retainedHistoryCandidates = []
                if recoveryCloudMode == .automatic {
                    beginCloudMonitoring()
                    finishCloudMonitoring(legacyURL: legacy, report: nil, startupNotice: gate.notice)
                }
                storageGeneration = UUID()
                return
            } catch { storageError = error.localizedDescription }
        }
        _ = await recoverRetainedHistory()
    }

    func recoverRetainedCopy(_ candidate: RetainedHistoryRecovery.Candidate) async {
        guard storageError != nil, !isPreparingStorage,
              retainedHistoryCandidates.contains(where: { $0.id == candidate.id }) else { return }
        isPreparingStorage = true
        isRecoveringRetainedHistory = true
        defer { isPreparingStorage = false; isRecoveringRetainedHistory = false }
        do { replaceWithRecoveredHistory(try await RetainedHistoryRecovery.recover(candidate, root: storageRoot)) }
        catch { storageError = "This saved copy could not finish opening. All original files were kept. " + error.localizedDescription }
    }

    func loadRetainedHistoryCandidates() {
        guard let legacy = retainedLegacyStore else { return }
        let active = Set(container.configurations.map { $0.url.standardizedFileURL })
        retainedHistoryCandidates = RetainedHistoryRecovery.candidates(legacy: legacy, root: storageRoot)
            .filter { !active.contains($0.url.standardizedFileURL) }
    }

    func importReviewedRetainedCopy(_ candidate: RetainedHistoryRecovery.Candidate, includePhotos: Bool) async throws {
        guard isUsingRecoveredHistory || isUsingContinuedHistory,
              retainedHistoryCandidates.contains(where: { $0.id == candidate.id }) else {
            throw CoachLocalOwnership.migrationError("This retained copy is no longer available for review.")
        }
        let destination = container.mainContext
        let generation = WearableWorkoutInboxService.localDataPurgeGeneration
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewedHistory-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let saved = try await RetainedHistoryRecovery.recover(candidate, root: storageRoot, reviewDirectory: scratch)
        var snapshot = try DataBackupService.capture(context: saved.container.mainContext)
        if !includePhotos {
            snapshot.coach?.photos = []
            snapshot.physicalRecords?.rows.removeAll { $0.collection == "coach.photos" }
        }
        let photoDirectory = CoachPersistence.directory(for: saved.assetStoreURL?.deletingLastPathComponent())
            .appendingPathComponent("Photos", isDirectory: true)
        let file = snapshot
        let archive = try await Task.detached(priority: .userInitiated) {
            try CoachHistoryArchive.export(file, includePhotos: includePhotos, photoDirectory: photoDirectory)
        }.value
        defer { try? FileManager.default.removeItem(at: archive) }
        try Task.checkCancellation()
        guard container === destination.container,
              WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(generation, context: destination) else {
            throw CancellationError()
        }
        try await DataBackupService.import(from: archive, context: destination)
    }

    private func replaceWithRecoveredHistory(_ recovered: RetainedHistoryRecovery.Opened) {
        let placeholder = container
        container = recovered.container
        WearableWorkoutInboxService.retireLocalStore(placeholder)
        cloudEventObserver?.stop()
        storageError = nil
        needsLegacyMigration = false
        retainedHistoryCandidates = []
        useRecoveredHistory(recovered.notice, assetStoreURL: recovered.assetStoreURL)
        storageGeneration = UUID()
    }

    private func useRecoveredHistory(_ notice: String, assetStoreURL: URL? = nil) {
        LocalHistoryContinuation.activate(storeURL: assetStoreURL)
        isCloudBacked = false
        isCoachLocal = true
        isUsingRecoveredHistory = true
        isUsingContinuedHistory = false
        cloudHistoryStatus.openStore(identifier: nil, cloudBacked: false, repairPending: false, attention: notice)
    }

    struct CloudHistoryStartupGate: Equatable {
        var defersPreparation: Bool
        var notice: String?
    }

    /// Routine launches use normal sync. The sole-owner network check is reserved
    /// for a retained-history inspection or restoration the user requested.
    static func cloudHistoryStartupGate(automatic: Bool, repairEnabled: Bool, legacyURL: URL,
                                        ownershipRoot: URL,
                                        preflightRequested: Bool = false) -> CloudHistoryStartupGate {
        let unverifiedOpen = CloudSyncRestoration.opensDespiteUnverifiedJournal(
            legacyURL: legacyURL, ownershipRoot: ownershipRoot)
        return CloudHistoryStartupGate(
            defersPreparation: automatic && repairEnabled && preflightRequested,
            notice: unverifiedOpen ? CloudSyncRestoration.unverifiedJournalNotice : nil)
    }

    /// One process-wide task owns preflight storage. View-task cancellation or
    /// multiple windows must not open another coordinator for the same files.
    func prepareStorageIfNeeded() async {
        guard isPreparingStorage else { return }
        if let startupTask { await startupTask.value; return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.isRecoveringRetainedHistory {
                _ = await self.recoverRetainedHistory()
                self.isRecoveringRetainedHistory = false
                self.isPreparingStorage = false
            } else {
                await self.finishDeferredStartup()
            }
        }
        startupTask = task
        await task.value
    }

    func continueWithoutCloudCheck() {
        guard isPreparingStorage, !isRecoveringRetainedHistory else { return }
        isContinuingLocally = true
        startupTask?.cancel()
        // Canceling before a cloud save starts also revokes its pending approval.
        let request = CloudHistoryRestorePlanStore(directory: storageRoot.appendingPathComponent("CloudHistoryRepair"))
        do {
            try request.cancel()
            try request.finishInspection()
        } catch {
            cloudCancellationError = "Local history will open, but a previously approved restore or check may still run on the next launch. Review iCloud History in Settings before closing the app."
        }
    }

    func continueWithNewLocalHistory() async {
        guard storageError != nil, !isPreparingStorage else { return }
        isPreparingStorage = true
        isRecoveringRetainedHistory = true
        defer { isPreparingStorage = false; isRecoveringRetainedHistory = false }
        if await recoverRetainedHistory() { return }
        do {
            let (local, url) = try LocalHistoryContinuation.create(root: storageRoot) {
                try Self.makeLocalContainer(url: $0)
            }
            try RetainedHistoryRecovery.retainSelectionForContinuation(root: storageRoot)
            replaceWithContinuedHistory(local, at: url)
        } catch {
            storageError = "New local history could not be saved. Check available storage and unlock your device, then try again. Your existing files were kept. " + error.localizedDescription
        }
    }

    private func replaceWithContinuedHistory(_ local: ModelContainer, at url: URL) {
        let placeholder = container
        container = local
        WearableWorkoutInboxService.retireLocalStore(placeholder)
        cloudEventObserver?.stop()
        isCloudBacked = false
        isCoachLocal = true
        storageError = nil
        needsLegacyMigration = false
        retainedHistoryCandidates = []
        useContinuedHistory(at: url)
        storageGeneration = UUID()
    }

    private func useContinuedHistory(at url: URL) {
        LocalHistoryContinuation.activate(storeURL: url)
        isUsingContinuedHistory = true
        isUsingRecoveredHistory = false
        cloudHistoryStatus.openStore(identifier: nil, cloudBacked: false, repairPending: false,
                                     attention: LocalHistoryContinuation.notice)
    }

    private func finishDeferredStartup() async {
        defer {
            deferredLegacyStore = nil
            isPreparingStorage = false
            isContinuingLocally = false
        }
        guard let legacyStore = deferredLegacyStore else { return }
        do {
            let coachURL = try CloudSyncRestoration.prepare(legacyURL: legacyStore,
                                                          ownershipRoot: storageRoot)
            let report: CloudHistoryMissingRecordRepair.Report?
            if isContinuingLocally { report = nil }
            else { report = try await cloudPreflight(legacyStore) }
            beginCloudMonitoring()
            let opened = try Self.openCloudHistory(mode: isContinuingLocally ? .none : .automatic) { requestedMode in
                try CloudSyncRestoration.makeContainer(legacyURL: legacyStore, coachURL: coachURL, cloudKitMode: requestedMode)
            }
            isCloudBacked = opened.isCloudBacked
            let placeholder = container
            container = opened.container
            WearableWorkoutInboxService.retireLocalStore(placeholder)
            isCoachLocal = true
            storageError = nil
            storageGeneration = UUID()
            finishCloudMonitoring(legacyURL: legacyStore, report: report)
        } catch {
            cloudEventObserver?.stop()
            storageError = error.localizedDescription
            // The preflight owner has finished and released its temporary stores.
            retainedLegacyStore = legacyStore
            isRecoveringRetainedHistory = true
            _ = await recoverRetainedHistory()
            isRecoveringRetainedHistory = false
        }
    }

    /// The factory is also exercised with disposable local stores; a successful
    /// local fallback must remain distinguishable from an iCloud-backed open.
    static func openCloudHistory(mode: CloudKitMode,
                                 opening: (CloudKitMode) throws -> ModelContainer) throws -> (container: ModelContainer, isCloudBacked: Bool) {
        do { return (try opening(mode), mode == .automatic) }
        catch {
            guard mode == .automatic else { throw error }
            return (try opening(.none), false)
        }
    }

    private func beginCloudMonitoring() {
        cloudEventObserver?.stop()
        cloudEventObserver = CloudHistoryEventObserver { [weak self] event in
            self?.cloudHistoryStatus.receive(event)
        }
    }

    private func finishCloudMonitoring(legacyURL: URL, report: CloudHistoryMissingRecordRepair.Report?,
                                       startupNotice: String? = nil, previousVerificationAt: Date? = nil) {
        // A static metadata read identifies the existing owner; it does not open
        // another container or coordinator against its files.
        let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: legacyURL)
        let identifier = metadata?[NSStoreUUIDKey] as? String
        cloudHistoryStatus.openStore(identifier: identifier, cloudBacked: isCloudBacked,
                                     repairPending: report?.requiresRepair ?? false,
                                     accountUnavailable: report?.accountIsUnavailable ?? false,
                                     attention: startupNotice ?? report?.userAttention,
                                     previousVerificationAt: previousVerificationAt)
        let reviewStore = CloudHistoryRestorePlanStore(directory: storageRoot.appendingPathComponent("CloudHistoryRepair"))
        let authorization = try? reviewStore.authorization()
        let retainedPlan = try? reviewStore.plan()
        let pendingReview = retainedPlan?.reviewForDisplay(storeIdentifier: identifier, authorization: authorization)
        cloudRestoreReview = report?.restoreReview ?? pendingReview
        cloudRestoreScheduled = cloudRestoreReview?.id == authorization?.reviewID && authorization?.state == .pending
        cloudReviewRequested = (try? reviewStore.inspectionIsRequested()) ?? false
        updateCloudRestoreStatus()
        if isCloudBacked, let identifier { cloudEventObserver?.bind(to: identifier) }
        else { cloudEventObserver?.stop() }
        if !AppLaunchConfiguration.current.shouldSkipAutomationSideEffects {
            Task { @MainActor [weak self] in await self?.checkCloudAccountStatus() }
        }
    }

    func scheduleCloudRestore(reviewID: UUID) throws {
        guard cloudRestoreReview?.id == reviewID else { throw CloudHistoryRestoreError.reviewUnavailable }
        #if DEBUG
        if !AppLaunchConfiguration.current.usesIsolatedStore {
            try CloudHistoryRestorePlanStore().authorize(reviewID: reviewID)
        }
        #else
        try CloudHistoryRestorePlanStore().authorize(reviewID: reviewID)
        #endif
        cloudRestoreScheduled = true
        updateCloudRestoreStatus()
    }

    func cancelCloudRestore() throws {
        #if DEBUG
        if !AppLaunchConfiguration.current.usesIsolatedStore { try CloudHistoryRestorePlanStore().cancel() }
        #else
        try CloudHistoryRestorePlanStore().cancel()
        #endif
        cloudRestoreScheduled = false
        updateCloudRestoreStatus()
    }

    func requestCloudHistoryReview() throws {
        guard !cloudRestoreScheduled else { throw CloudHistoryRestoreError.authorizationUnavailable }
        #if DEBUG
        if !AppLaunchConfiguration.current.usesIsolatedStore { try CloudHistoryRestorePlanStore().requestInspection() }
        #else
        try CloudHistoryRestorePlanStore().requestInspection()
        #endif
        cloudReviewRequested = true
        updateCloudRestoreStatus()
    }

    private func updateCloudRestoreStatus() {
        cloudHistoryStatus.setRestoreReview(count: cloudRestoreReview?.recordCount, scheduled: cloudRestoreScheduled,
                                           inspectionRequested: cloudReviewRequested)
    }

    /// Account checks never reopen storage, rerun preflight, or force a sync.
    /// Retrying the sole-owner repair/offline fallback requires a normal relaunch.
    func checkCloudAccountStatus() async {
        guard cloudHistoryStatus.isEnabled, !isCheckingCloudAccount else { return }
        isCheckingCloudAccount = true
        defer { isCheckingCloudAccount = false }
        #if DEBUG
        if AppLaunchConfiguration.current.usesIsolatedStore {
            cloudHistoryStatus.checkedAccount(.available)
            return
        }
        #endif
        do {
            let configuration = CKOperation.Configuration()
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            let status = try await CKContainer(identifier: "iCloud.com.workingout.jorsh")
                .configuredWith(configuration: configuration) { try await $0.accountStatus() }
            cloudHistoryStatus.checkedAccount(status == .available ? .available : .unavailable)
        } catch {
            cloudHistoryStatus.checkedAccount(.unknown)
        }
    }

    #if DEBUG
    convenience init(deferredHistoryForRegression legacy: URL, ownershipRoot root: URL,
                     preflight: @escaping (URL) async throws -> CloudHistoryMissingRecordRepair.Report) {
        precondition(AppLaunchConfiguration.current.usesIsolatedStore
                     && Self.isSyntheticDescendant(root, of: FileManager.default.temporaryDirectory))
        self.init(inMemory: true, cloudKitMode: .none)
        storageRoot = root
        deferredLegacyStore = legacy
        isCoachLocal = false
        isPreparingStorage = true
        cloudPreflight = preflight
        cloudHistoryStatus.prepare()
    }

    private convenience init(unavailableHistoryFixtureReset reset: Bool, fixture: String?) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UITestUnavailableHistory", isDirectory: true)
        let ownership = folder.appendingPathComponent("ownership", isDirectory: true)
        let legacy = folder.appendingPathComponent("default.store")
        do {
            if reset, FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            let restoration = ownership.appendingPathComponent("iCloudRestoration", isDirectory: true)
            try CoachLocalOwnership.prepareDirectory(restoration)
            if reset || !FileManager.default.fileExists(atPath: legacy.path) {
                try Data("synthetic-unreadable-history".utf8).write(to: legacy)
                try Data("synthetic-unreadable-journal".utf8).write(to: restoration.appendingPathComponent("restoration.json"))
                if fixture == "unavailable_recovered_history" || fixture == "unavailable_continued_history" {
                    let recovered = ownership.appendingPathComponent(fixture == "unavailable_recovered_history" ? "RecoveredHistory" : "ContinuedHistory")
                    try CoachLocalOwnership.prepareDirectory(recovered)
                    try Data("synthetic unreadable recovered selection".utf8).write(to: recovered.appendingPathComponent("selection.json"))
                }
            }
        } catch { preconditionFailure("Could not create isolated unavailable-history fixture: \(error)") }
        self.init(restoringCloudKit: .none, inMemory: false, legacyStore: legacy, ownershipRoot: ownership)
    }

    private convenience init(retainedHistoryFixtureReset reset: Bool, reviewRequired: Bool) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UITestRetainedHistory-\(reviewRequired)")
        let ownership = folder.appendingPathComponent("ownership")
        let legacy = folder.appendingPathComponent("default.store")
        do {
            if reset, FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            if !FileManager.default.fileExists(atPath: legacy.path) {
                _ = try RetainedHistoryRecoveryRegressionChecks.seedLegacy(at: legacy)
                if reviewRequired {
                    let copy = try CoachLocalOwnership.newStagingStore(root: ownership)
                    try CoachLocalOwnership.copyStore(from: legacy, to: copy)
                    try CoachLocalOwnership.copyAuxiliaryFiles(from: legacy, to: copy)
                    try CloudSyncRestoration.prepareClosedLocalStore(at: copy, modelTypes: Self.legacyModelTypes + CoachPersistence.modelTypes)
                    try Data("synthetic damaged selection".utf8).write(to: ownership.appendingPathComponent("selection.json"))
                } else {
                    let restoration = ownership.appendingPathComponent("iCloudRestoration")
                    try CoachLocalOwnership.prepareDirectory(restoration)
                    try Data("synthetic damaged Coach store".utf8).write(to: restoration.appendingPathComponent("coach.store"))
                }
            }
        } catch { preconditionFailure("Could not create isolated retained-history fixture: \(error)") }
        self.init(restoringCloudKit: .none, inMemory: false, legacyStore: legacy, ownershipRoot: ownership)
    }

    private func configureCloudStatusFixture() {
        guard AppLaunchConfiguration.current.usesIsolatedStore,
              let name = ProcessInfo.processInfo.environment["UITEST_CLOUD_HISTORY_STATE"] else { return }
        cloudHistoryStatus.prepare()
        cloudHistoryStatus.openStore(identifier: "synthetic-cloud-history", cloudBacked: name != "offline", repairPending: name == "repair")
        if name == "account" { cloudHistoryStatus.checkedAccount(.unavailable) }
        if ["imported", "failed"].contains(name) {
            cloudHistoryStatus.receive(.init(storeIdentifier: "synthetic-cloud-history", kind: .download,
                                             completedAt: Date(), succeeded: name == "imported"))
        }
        if ["review", "scheduled"].contains(name) {
            cloudRestoreReview = CloudHistoryRestoreReview(id: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!,
                recordCount: 3, entityCounts: ["WorkoutSession": 2, "WeightEntry": 1],
                earliestDate: Date(timeIntervalSince1970: 1_700_000_000), latestDate: Date(timeIntervalSince1970: 1_710_000_000), createdAt: Date())
            cloudRestoreScheduled = name == "scheduled"
            updateCloudRestoreStatus()
        }
    }
    #endif

    #if DEBUG
    // Retained only for regression coverage of the 2.5 migration format.
    private init(inMemory: Bool, storageRoot: URL, legacyStore: URL) {
        self.storageRoot = storageRoot
        retainedLegacyStore = legacyStore
        do {
            if inMemory {
                container = try Self.makeLocalContainer(inMemory: true)
                isCoachLocal = true
                return
            }
            if let selectedURL = try CoachLocalOwnership.selectedStoreURL(root: storageRoot) {
                container = try Self.openSelectedLocalContainer(selectedURL)
                isCoachLocal = true
                return
            }
            let manager = FileManager.default
            let sourceExists = manager.fileExists(atPath: legacyStore.path)
            let support = legacyStore.deletingLastPathComponent().appendingPathComponent(".\(legacyStore.deletingPathExtension().lastPathComponent)_SUPPORT")
            let hasFragments = manager.fileExists(atPath: legacyStore.path + "-wal") || manager.fileExists(atPath: legacyStore.path + "-shm") || manager.fileExists(atPath: support.path)
            var hasUnselectedStorage = false
            if manager.fileExists(atPath: storageRoot.path) {
                hasUnselectedStorage = !(try manager.contentsOfDirectory(at: storageRoot, includingPropertiesForKeys: nil)).isEmpty
            }
            if sourceExists || hasFragments || hasUnselectedStorage {
                container = try Self.makeLocalContainer(inMemory: true)
                needsLegacyMigration = sourceExists
                storageError = sourceExists
                    ? "Your existing history needs a verified local copy before you can continue. New entries will stay on this device. Other devices and retained iCloud records will not be changed."
                    : "An incomplete history or migration was found. Its files are retained; recovery is needed before creating new history."
                return
            }
            let destination = try CoachLocalOwnership.newStagingStore(root: storageRoot)
            container = try Self.makeLocalContainer(url: destination)
            try container.mainContext.save()
            try CoachLocalOwnership.select(destination, legacy: legacyStore, root: storageRoot)
            isCoachLocal = true
        } catch {
            do { container = try Self.makeLocalContainer(inMemory: true) }
            catch { fatalError("Could not initialize storage recovery screen: \(error)") }
            storageError = error.localizedDescription
        }
    }

    static func isSyntheticDescendant(_ child: URL, of parent: URL) -> Bool {
        // On iOS, resolving an entirely nonexistent tail may leave /var versus
        // /private/var aliases unresolved. Resolve its existing ancestor first.
        func canonicalParts(_ url: URL) -> [String]? {
            var ancestor = url.standardizedFileURL
            var tail: [String] = []
            while !FileManager.default.fileExists(atPath: ancestor.path) {
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: ancestor.path)) != nil { return nil }
                guard ancestor.path != "/" else { return nil }
                tail.append(ancestor.lastPathComponent)
                ancestor.deleteLastPathComponent()
            }
            if !tail.isEmpty {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: ancestor.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return nil }
            }
            return ancestor.resolvingSymlinksInPath().standardizedFileURL.pathComponents + tail.reversed()
        }
        guard let childParts = canonicalParts(child), let parentParts = canonicalParts(parent) else { return false }
        return childParts.count > parentParts.count
            && Array(childParts.prefix(parentParts.count)) == parentParts
    }

    /// Uses the production startup decision with paths owned by a test fixture.
    convenience init(storageRootForRegression root: URL, legacyStoreForRegression legacy: URL) {
        precondition(Self.isSyntheticDescendant(root, of: FileManager.default.temporaryDirectory))
        precondition(Self.isSyntheticDescendant(legacy, of: root.deletingLastPathComponent()))
        self.init(inMemory: false, storageRoot: root, legacyStore: legacy)
    }

    func migrateForStorageRegression(interruptAfter: String?) async throws {
        guard !isCoachLocal, needsLegacyMigration, let source = retainedLegacyStore else { return }
        guard !isMigratingHistory else { throw CoachLocalOwnership.migrationError("A history copy is already in progress.") }
        guard !RunTracker.shared.hasRecoverableActivity else {
            throw CoachLocalOwnership.migrationError("Resolve the recoverable run before changing storage.")
        }
        isMigratingHistory = true
        defer { isMigratingHistory = false }
        do {
            let lock = try CoachLocalOwnership.MigrationLock(root: storageRoot)
            defer { withExtendedLifetime(lock) {} }
            // An earlier call may have committed selection immediately before
            // being interrupted. Reopen it, never recopy over later local work.
            if let selected = try CoachLocalOwnership.selectedStoreURL(root: storageRoot) {
                let old = container
                container = try Self.openSelectedLocalContainer(selected)
                WearableWorkoutInboxService.retireLocalStore(old)
                isCoachLocal = true; needsLegacyMigration = false; storageError = nil
                storageGeneration = UUID()
                return
            }
            var journal = try CoachLocalOwnership.beginMigration(source: source, root: storageRoot)
            if let checkpoint = journal.checkpoint {
                let current = try await Task.detached(priority: .userInitiated) { try CoachLocalOwnership.rawCheckpoint(source) }.value
                if current.identity != checkpoint {
                    // This is a new explicit retry, not automatic fallback. A
                    // changed source requires a fresh stage; retain the older
                    // stage and journal so neither history is lost.
                    journal = try CoachLocalOwnership.restartUnselectedMigration(journal, source: source, root: storageRoot)
                }
            }
            let destination = CoachLocalOwnership.destination(for: journal, root: storageRoot)
            if interruptAfter == "allocated" { throw CoachLocalOwnership.migrationError("Synthetic interruption after allocation.") }
            if journal.phase == "allocated" {
                let owned = destination.deletingLastPathComponent()
                // Only this journal-owned, unselected stage can be discarded.
                if FileManager.default.fileExists(atPath: owned.path) { try FileManager.default.removeItem(at: owned) }
                try CoachLocalOwnership.prepareDirectory(owned)
                let checkpoint = try await Task.detached(priority: .userInitiated) {
                    let before = try CoachLocalOwnership.rawCheckpoint(source, phase: "Retained source before copy")
                    try CoachLocalOwnership.copyStore(from: source, to: destination)
                    try CoachLocalOwnership.copyAuxiliaryFiles(from: source, to: destination)
                    let copy = try CoachLocalOwnership.rawCheckpoint(destination, phase: "Unselected snapshot after backup")
                    let after = try CoachLocalOwnership.rawCheckpoint(source, phase: "Retained source after copy")
                    guard before.identity == copy.identity, before.identity == after.identity else {
                        throw CoachLocalOwnership.migrationError("The original history changed while being copied. Nothing was selected.")
                    }
                    return before
                }.value
                journal.checkpoint = checkpoint.identity
                journal.phase = "copied"
                try CoachLocalOwnership.writeJournal(journal, root: storageRoot)
            }
            if interruptAfter == "copied" { throw CoachLocalOwnership.migrationError("Synthetic interruption after copy.") }
            try Task.checkCancellation()
            let checkpoint = try await Task.detached(priority: .userInitiated) { try CoachLocalOwnership.rawCheckpoint(source) }.value
            guard checkpoint.identity == journal.checkpoint else {
                throw CoachLocalOwnership.migrationError("The retained source changed after the copy. Recovery is needed before retrying.")
            }
            // A previous interrupted attempt may already have opened this
            // unselected copy with the full schema. Check every original field.
            let compiledColumns = try CoachLocalOwnership.compiledMigrationColumns(for: Self.legacyModelTypes + CoachPersistence.modelTypes)
            try CoachLocalOwnership.verifyRetainedColumns(checkpoint, at: destination, allowedNewTables: Self.addedLocalSchemaTables, allowedNewColumns: compiledColumns)
            let local = try Self.makeLocalContainer(url: destination)
            try CoachLocalOwnership.verifyRetainedColumns(checkpoint, at: destination, allowedNewTables: Self.addedLocalSchemaTables, allowedNewColumns: compiledColumns)
            // Exercise typed model decoding as well as raw column fidelity.
            _ = try CoachLocalOwnership.identityInventory(local.mainContext)
            _ = try CoachLocalOwnership.snapshotDigest(local.mainContext)
            guard !RunTracker.shared.hasRecoverableActivity else {
                throw CoachLocalOwnership.migrationError("A recoverable run appeared during the copy. Nothing was selected.")
            }
            let currentSource = try await Task.detached(priority: .userInitiated) { try CoachLocalOwnership.rawCheckpoint(source) }.value
            guard currentSource.identity == checkpoint.identity else {
                throw CoachLocalOwnership.migrationError("The retained source changed during verification. Nothing was selected.")
            }
            guard !RunTracker.shared.hasRecoverableActivity else {
                throw CoachLocalOwnership.migrationError("A recoverable run appeared before selection. Nothing was switched.")
            }
            try Task.checkCancellation()
            journal.phase = "verified"
            try CoachLocalOwnership.writeJournal(journal, root: storageRoot)
            if interruptAfter == "verified" { throw CoachLocalOwnership.migrationError("Synthetic interruption after verification.") }
            try CoachLocalOwnership.select(destination, legacy: source, root: storageRoot, journal: journal)
            if interruptAfter == "selected" { throw CoachLocalOwnership.migrationError("Synthetic interruption after selection.") }
            journal.phase = "active"
            try CoachLocalOwnership.writeJournal(journal, root: storageRoot)
            let old = container
            container = local
            WearableWorkoutInboxService.retireLocalStore(old)
            isCoachLocal = true; needsLegacyMigration = false; storageError = nil
            storageGeneration = UUID()
        } catch {
            storageError = error.localizedDescription
            throw error
        }
    }

    private func adoptLocalOwnership(prepareDestination: () throws -> URL,
                                    select: (URL, URL) throws -> Void) async throws {
        guard !isCoachLocal, storageError == nil else { return }
        guard !RunTracker.shared.hasRecoverableActivity else {
            throw CoachLocalOwnership.OwnershipError.unavailable("Save or discard the active run before changing storage.")
        }
        try container.mainContext.save()
        let sourceContainer = container
        guard let source = sourceContainer.configurations.first?.url else {
            throw CoachLocalOwnership.OwnershipError.unavailable("The original store location could not be resolved.")
        }
        let before = try CoachLocalOwnership.identityInventory(sourceContainer.mainContext)
        let contentBefore = try CoachLocalOwnership.snapshotDigest(sourceContainer.mainContext)
        let destination = try prepareDestination()
        try await Task.detached(priority: .userInitiated) {
            try CoachLocalOwnership.copyStore(from: source, to: destination)
            try CoachLocalOwnership.copyAuxiliaryFiles(from: source, to: destination)
        }.value
        let localContainer = try Self.makeLocalContainer(url: destination)
        let after = try CoachLocalOwnership.identityInventory(localContainer.mainContext)
        let freshSource = ModelContext(sourceContainer)
        let latest = try CoachLocalOwnership.identityInventory(freshSource)
        let contentAfter = try CoachLocalOwnership.snapshotDigest(localContainer.mainContext)
        let contentLatest = try CoachLocalOwnership.snapshotDigest(freshSource)
        guard before == after, before == latest, contentBefore == contentAfter,
              contentBefore == contentLatest, !sourceContainer.mainContext.hasChanges else {
            throw CoachLocalOwnership.OwnershipError.unavailable("Records changed while preparing the local copy. Nothing was switched. Please retry.")
        }
        try select(destination, source)
        WearableWorkoutInboxService.retireLocalStore(sourceContainer)
        container = localContainer
        isCloudBacked = false
        isCoachLocal = true
        storageGeneration = UUID()
    }

    #endif

    /// The signature changes after imports, cloud merges, library edits, or a
    /// maintenance-version bump. Only successful maintenance advances the gate.
    func reconcileExerciseLibraryIfNeeded(force: Bool = false) {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let key = "exerciseLibrary.maintenance.v1"
        func signature() throws -> String {
            let definitions = try context.fetch(FetchDescriptor<ExerciseDefinition>())
            let rows = definitions.map {
                "\($0.id.uuidString)|\($0.name)|\($0.muscleGroup)|\($0.isUserDefined)"
            }.sorted().joined(separator: "\n")
            return SHA256.hash(data: Data(rows.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        guard let before = try? signature() else { return }
        guard force || UserDefaults.standard.string(forKey: key) != before else { return }
        do {
            try ExerciseLibrary.populateInitialExercises(context: context)
            try Self.reclassifyArmExercises(in: context)
            try Self.deduplicateExerciseDefinitions(in: context)
            try Self.unifySynonymousExerciseDefinitions(in: context)
            try context.save()
            UserDefaults.standard.set(try signature(), forKey: key)
        } catch {
            // Leave the gate open for a retry. No partial edits reach the shared context.
            context.rollback()
        }
    }

    /// Restored definitions may share a synced UUID. Only move the physical row's own logs.
    private static func mergeDefinition(_ source: ExerciseDefinition, into target: ExerciseDefinition,
                                        in context: ModelContext, replaceMissingName: Bool) throws {
        let id = source.id
        let descriptor = FetchDescriptor<ExerciseLog>(predicate: #Predicate { $0.exerciseDefinition?.id == id })
        for log in try context.fetch(descriptor)
            where log.exerciseDefinition?.persistentModelID == source.persistentModelID {
            log.exerciseDefinition = target
            if log.exerciseName?.lowercased() == source.name.lowercased() || (replaceMissingName && log.exerciseName == nil) {
                log.exerciseName = target.name
            }
        }
        context.delete(source)
    }

    /// The caller saves the entire maintenance batch in an isolated context.
    @discardableResult
    static func deduplicateExerciseDefinitions(in context: ModelContext) throws -> Int {
        let defs = try context.fetch(FetchDescriptor<ExerciseDefinition>())

        struct Key: Hashable {
            let name: String
            let muscleGroup: String
        }
        let groups = Dictionary(grouping: defs) { definition in
            Key(name: WorkoutStatistics.normalizeExerciseName(definition.name),
                muscleGroup: definition.muscleGroup.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        
        var removedCount = 0
        for items in groups.values where items.count > 1 {
            let keeper = items.first(where: { !$0.isUserDefined }) ?? items[0]
            for duplicate in items where duplicate.persistentModelID != keeper.persistentModelID {
                try mergeDefinition(duplicate, into: keeper, in: context, replaceMissingName: false)
                removedCount += 1
            }
        }
        return removedCount
    }

    static func unifySynonymousExerciseDefinitions(in context: ModelContext) throws {
        for (from, to, group) in ExerciseCatalogMetadata.launchSynonymMerges {
            let synonyms = try context.fetch(FetchDescriptor<ExerciseDefinition>(
                predicate: #Predicate { $0.name == from && $0.muscleGroup == group }))
            guard !synonyms.isEmpty else { continue }
            let canonical: ExerciseDefinition
            if let existing = try context.fetch(FetchDescriptor<ExerciseDefinition>(
                predicate: #Predicate { $0.name == to && $0.muscleGroup == group })).first {
                canonical = existing
            } else {
                canonical = ExerciseDefinition(name: to, muscleGroup: group, isUserDefined: false)
                context.insert(canonical)
            }
            for synonym in synonyms {
                try mergeDefinition(synonym, into: canonical, in: context, replaceMissingName: true)
            }
        }
    }

    // Split legacy "Arms" group into "Biceps" and "Triceps" when names match
    private static func reclassifyArmExercises(in context: ModelContext) throws {
        let fd = FetchDescriptor<ExerciseDefinition>(predicate: #Predicate { $0.muscleGroup == "Arms" })
        let defs = try context.fetch(fd)
        let bicepsNames: Set<String> = [
            "bicep curls", "dumbbell bicep curls", "machine bicep curls",
            "hammer curls", "preacher curls", "concentration curls", "reverse grip curls"
        ]
        let tricepsNames: Set<String> = [
            "tricep pushdowns", "tricep pushdowns (cable)", "tricep extensions",
            "overhead tricep extension (dumbbell)", "skull crushers", "close grip bench press", "dips"
        ]
        for d in defs {
            let key = d.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if bicepsNames.contains(key) { d.muscleGroup = "Biceps" }
            if tricepsNames.contains(key) { d.muscleGroup = "Triceps" }
        }
    }
} 
