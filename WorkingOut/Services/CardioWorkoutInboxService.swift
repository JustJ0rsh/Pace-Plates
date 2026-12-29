import CoreLocation
import Foundation
import HealthKit
import SwiftData

/// Imports cardio workouts from Apple Health into a review inbox. A wearable
/// representation is never allowed to overwrite an app-tracked activity by a
/// fuzzy match; the user explicitly links it or creates a new activity.
@MainActor
enum CardioWorkoutInboxService {
    struct SyncResult {
        let inserted: Int
        let errorMessage: String?
        var needsHealthPermission = false
        /// Health had nothing new, so saved records were not refreshed. Not a full refresh.
        var stoppedEarly = false

        static let noChanges = SyncResult(inserted: 0, errorMessage: nil)
    }

    private struct PageResult {
        let inserted: Int
        let observedChanges: Int
        let errorMessage: String?
        var needsHealthPermission = false
        var stoppedEarly = false
    }

    struct WorkoutDetails {
        let healthWorkoutUUID: String
        let sourceName: String
        let sourceBundleIdentifier: String
        let distanceMeters: Double
        let calories: Double?
        let heartRate: HealthKitManager.WorkoutHeartRateSummary
        var avgCadence: Double?
        var maxCadence: Double?
        var avgStrideLength: Double?
        var verticalOscillation: Double?
        var groundContactTime: Double?
        var avgPower: Double?
        var maxPower: Double?
        var routeData: Data?
        var elevation: (ascent: Double, descent: Double, min: Double, max: Double)?
    }

    /// What to read besides distance, calories and heart rate. An inbox item stores nothing more.
    enum ExtraReads {
        case none, metrics, metricsAndRoute

        /// A run keeps the route and climb it already has, so its route is read only to fill a gap.
        static func needed(by session: RunningSession?) -> Self {
            guard let session else { return .none }
            let missesRoute = session.totalAscent == nil || session.totalDescent == nil ||
                session.minElevation == nil || session.maxElevation == nil || session.locations.isEmpty
            return missesRoute ? .metricsAndRoute : .metrics
        }
    }

    private struct WorkoutRepresentation {
        let healthWorkoutUUID: String
        let workout: HKWorkout
        let sourceName: String
        let sourceBundleIdentifier: String
        let distanceMeters: Double
        let calories: Double?
        let heartRate: HealthKitManager.WorkoutHeartRateSummary
    }

    private static let replacementGracePeriod: TimeInterval = 24 * 60 * 60
    private static let candidateWindow: TimeInterval = 24 * 60 * 60
    private static let fingerprintDateTolerance: TimeInterval = 120
    private static let fingerprintDurationTolerance: TimeInterval = 180
    private static let fingerprintDistanceToleranceMeters: Double = 250
    private static let initialLookbackDays = 30
    private static let firstScanDateKey = "healthKit.cardioInboxFirstScanCutoff"
    private static var syncInProgress = false
    /// Set when a full refresh is asked for during a sync that could stop early.
    private static var fullRefreshRequested = false
    // An isolated refresh page may be suspended while the user reviews the inbox.
    // Never commit that stale page or advance its anchor past the user's decision.
    private static var reviewRevision = 0

    private struct SyncDependencies {
        var authorize: (@MainActor () async throws -> Void)?
        var fetchChanges: @MainActor (Int) async throws -> HealthKitManager.CardioWorkoutChanges
        var calories: @MainActor (HKWorkout) async -> Double?
        var heartRate: @MainActor (HKWorkout) async -> HealthKitManager.WorkoutHeartRateSummary
        var details: @MainActor (CardioWorkoutInboxItem, ExtraReads) async -> WorkoutDetails?
        var workouts: @MainActor (Set<UUID>) async -> [HKWorkout]?
        var purgeCutoff: @MainActor () -> Date?
        var persistAnchor: @MainActor (HKQueryAnchor?) -> Void
        var attempts: CardioHealthAttemptStore
        var now: @MainActor () -> Date

        @MainActor static var live: Self {
            .init(
                authorize: { try await HealthKitManager.shared.requestAuthorization() },
                fetchChanges: { limit in
                    try await HealthKitManager.shared.fetchCardioWorkoutChanges(resetAnchor: false, limit: limit, since: scanCutoffDate())
                },
                calories: { try? await HealthKitManager.shared.activeEnergyKilocalories(for: $0) },
                heartRate: { (try? await HealthKitManager.shared.heartRateSummary(for: $0)) ?? emptyHeartRateSummary },
                details: { await loadDetails(for: $0, reading: $1) },
                workouts: { try? await HealthKitManager.shared.workoutsForUUIDs($0) },
                purgeCutoff: { WearableWorkoutInboxService.localDataPurgeCutoffDate },
                persistAnchor: { HealthKitManager.shared.persistCardioWorkoutAnchor($0) },
                attempts: .shared, now: { Date() }
            )
        }
    }

    /// `stopsWithoutChanges` is only for syncs the user did not ask for, while the regular
    /// refresh is not due. Health's observer fires at every launch, even with no news.
    @discardableResult
    static func sync(
        context: ModelContext,
        pageLimit: Int = 50,
        requestAuthorization: Bool = false,
        stopsWithoutChanges: Bool = false
    ) async -> SyncResult {
        guard HKHealthStore.isHealthDataAvailable(),
              !AppLaunchConfiguration.current.shouldSkipAutomationSideEffects else { return .noChanges }
        return await sync(context: context, pageLimit: pageLimit, requestAuthorization: requestAuthorization,
                          stopsWithoutChanges: stopsWithoutChanges, dependencies: .live)
    }

    #if DEBUG
    static func syncForStorageRegression(
        context: ModelContext,
        stopsWithoutChanges: Bool = false,
        authorize: (@MainActor () async throws -> Void)? = nil,
        fetchChanges: @escaping @MainActor () async throws -> HealthKitManager.CardioWorkoutChanges,
        beforeDetails: (@MainActor () async -> Void)? = nil,
        details: (@MainActor (CardioWorkoutInboxItem, ExtraReads) async -> WorkoutDetails?)? = nil,
        workouts: @escaping @MainActor (Set<UUID>) async -> [HKWorkout]? = { _ in [] },
        attempts: CardioHealthAttemptStore? = nil,
        now: @escaping @MainActor () -> Date = { Date() },
        persistAnchor: @escaping @MainActor (HKQueryAnchor?) -> Void
    ) async -> SyncResult {
        precondition(AppLaunchConfiguration.current.isUITest)
        return await sync(context: context, pageLimit: 50, requestAuthorization: authorize != nil,
                          stopsWithoutChanges: stopsWithoutChanges, dependencies: .init(
            authorize: authorize, fetchChanges: { _ in try await fetchChanges() },
            calories: { _ in nil }, heartRate: { _ in emptyHeartRateSummary },
            details: { await beforeDetails?(); return await details?($0, $1) },
            workouts: workouts, purgeCutoff: { nil }, persistAnchor: persistAnchor,
            attempts: attempts ?? CardioHealthAttemptStore(url: nil), now: now
        ))
    }
    #endif

    private static func sync(
        context: ModelContext,
        pageLimit: Int,
        requestAuthorization: Bool,
        stopsWithoutChanges: Bool,
        dependencies: SyncDependencies
    ) async -> SyncResult {
        let expectedPurgeGeneration = WearableWorkoutInboxService.localDataPurgeGeneration
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else { return .noChanges }
        guard !syncInProgress else {
            // The running sync covers this request, so it may no longer stop early.
            if !stopsWithoutChanges { fullRefreshRequested = true }
            return SyncResult(inserted: 0, errorMessage: nil, stoppedEarly: stopsWithoutChanges)
        }
        syncInProgress = true
        fullRefreshRequested = false
        defer { syncInProgress = false }

        if requestAuthorization, let authorize = dependencies.authorize {
            do {
                try await authorize()
            } catch {
                return SyncResult(inserted: 0, errorMessage: error.localizedDescription)
            }
            guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else { return .noChanges }
        }

        var totalInserted = 0
        // Drain a short backlog in one refresh instead of requiring repeated
        // tab visits when several wearable activities arrived together.
        for pageIndex in 0..<5 {
            guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else { return .noChanges }
            let page = await performSingleSync(
                context: context,
                limit: max(pageLimit, 1),
                forceRefresh: requestAuthorization && pageIndex == 0,
                stopsWithoutChanges: stopsWithoutChanges && pageIndex == 0,
                expectedPurgeGeneration: expectedPurgeGeneration,
                dependencies: dependencies
            )
            totalInserted += page.inserted
            if let errorMessage = page.errorMessage {
                return SyncResult(inserted: totalInserted, errorMessage: errorMessage,
                                  needsHealthPermission: page.needsHealthPermission)
            }
            if page.stoppedEarly { return SyncResult(inserted: 0, errorMessage: nil, stoppedEarly: true) }
            if page.observedChanges < max(pageLimit, 1) { break }
        }
        return SyncResult(inserted: totalInserted, errorMessage: nil)
    }

    private static func performSingleSync(
        context: ModelContext,
        limit: Int,
        forceRefresh: Bool,
        stopsWithoutChanges: Bool,
        expectedPurgeGeneration: Int,
        dependencies: SyncDependencies
    ) async -> PageResult {
        // A suspended page must not leave partial edits in an autosaving view context.
        let revision = reviewRevision
        let pageContext = ModelContext(context.container)
        pageContext.autosaveEnabled = false
        var committed = false
        defer { if !committed { pageContext.rollback() } }
        let changes: HealthKitManager.CardioWorkoutChanges
        do {
            changes = try await dependencies.fetchChanges(limit)
        } catch {
            let failure = error as NSError
            return PageResult(
                inserted: 0,
                observedChanges: 0,
                errorMessage: error.localizedDescription,
                needsHealthPermission: failure.domain == HKErrorDomain &&
                    failure.code == HKError.errorAuthorizationNotDetermined.rawValue
            )
        }

        guard WearableWorkoutInboxService
            .isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
            return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
        }

        if stopsWithoutChanges, !fullRefreshRequested, changes.added.isEmpty, changes.deleted.isEmpty,
           !isAwaitingMetrics(in: pageContext, now: dependencies.now()) {
            dependencies.persistAnchor(changes.newAnchor)
            return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil, stoppedEarly: true)
        }

        let sessions: [RunningSession]
        var items: [CardioWorkoutInboxItem]
        do {
            sessions = try pageContext.fetch(FetchDescriptor<RunningSession>())
            items = try pageContext.fetch(FetchDescriptor<CardioWorkoutInboxItem>())
        } catch {
            return PageResult(
                inserted: 0,
                observedChanges: 0,
                errorMessage: "The cardio inbox could not read its local data."
            )
        }

        var inserted = 0
        let addedUUIDs = Set(changes.added.map { $0.uuid.uuidString })
        let purgeCutoff = dependencies.purgeCutoff()

        for workout in changes.added {
            if let purgeCutoff, workout.endDate <= purgeCutoff { continue }
            guard let activityType = activityKey(for: workout.workoutActivityType) else {
                continue
            }
            let uuid = workout.uuid.uuidString

            let exact = sessions.filter { knownHealthUUIDs(for: $0).contains(uuid) }
            if let exactSession = exact.first {
                guard exact.count == 1 else { continue }
                // The app already knows this exact Health representation.
                if exactSession.healthWorkoutUUID == nil,
                   workout.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier {
                    exactSession.healthWorkoutUUID = uuid
                }
                if exactSession.healthWorkoutUUID == uuid,
                   workout.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier {
                    setImportedDistance(
                        HealthKitManager.recordedDistanceMeters(for: workout),
                        on: exactSession
                    )
                }
                continue
            }

            // Pace-owned workouts carry the local RunningSession ID. This closes
            // the observer race between Health saving the workout and SwiftData
            // persisting the returned UUID.
            if workout.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier,
               let externalID = normalizedMetadataString(
                    workout.metadata?[HKMetadataKeyExternalUUID]
               ),
               let localID = UUID(uuidString: externalID),
               let localSession = uniqueSession(id: localID, in: sessions) {
                localSession.healthWorkoutUUID = uuid
                addHealthUUID(uuid, to: localSession)
                continue
            }

            let caloriesValue = await dependencies.calories(workout)
            guard WearableWorkoutInboxService
                .isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
                return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
            }
            let heartRate = await dependencies.heartRate(workout)
            guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
                return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
            }

            let candidate = CardioWorkoutInboxItem(
                healthWorkoutUUID: uuid,
                startDate: workout.startDate,
                endDate: workout.endDate,
                activityType: activityType,
                distanceMeters: HealthKitManager.recordedDistanceMeters(
                    for: workout
                ),
                duration: workout.duration,
                calories: positive(caloriesValue),
                avgHeartRate: heartRate.average,
                maxHeartRate: heartRate.maximum,
                minHeartRate: heartRate.minimum,
                sourceName: workout.sourceRevision.source.name,
                sourceBundleIdentifier: workout.sourceRevision.source.bundleIdentifier,
                healthSyncIdentifier: normalizedMetadataString(
                    workout.metadata?[HKMetadataKeySyncIdentifier]
                ),
                healthSyncVersion: metadataInt(
                    workout.metadata?[HKMetadataKeySyncVersion]
                ),
                healthExternalUUID: normalizedMetadataString(
                    workout.metadata?[HKMetadataKeyExternalUUID]
                ),
                metricSourceHealthWorkoutUUID: heartRate.hasValues ? uuid : nil,
                metricSourceName: heartRate.hasValues
                    ? workout.sourceRevision.source.name : nil,
                metricSourceBundleIdentifier: heartRate.hasValues
                    ? workout.sourceRevision.source.bundleIdentifier : nil
            )
            recordCurrentSyncVersion(on: candidate)

            if let existing = items.first(where: {
                knownHealthUUIDs(for: $0).contains(uuid) ||
                    sameLogicalWorkout($0, candidate)
            }) {
                merge(candidate, into: existing)
                let details = await dependencies.details(existing, .needed(by: linkedSession(for: existing, in: sessions)))
                guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
                    return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
                }
                applySyncDetails(details, to: existing, sessions: sessions)
            } else {
                // The page refresh computes suggestions after all metrics and identities settle.
                pageContext.insert(candidate)
                items.append(candidate)
                inserted += 1
            }
        }

        reconcileDeletions(
            changes.deletedUUIDs.filter { !addedUUIDs.contains($0) },
            items: items,
            sessions: sessions
        )
        var attempts = dependencies.attempts.attempts
        await refreshMissingMetrics(
            attempts: &attempts,
            items: items,
            sessions: sessions,
            forceRefresh: forceRefresh,
            expectedPurgeGeneration: expectedPurgeGeneration,
            context: context,
            dependencies: dependencies
        )
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
            return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
        }
        await refreshImportedDistances(
            attempts: &attempts,
            items: items,
            sessions: sessions,
            forceRefresh: forceRefresh,
            expectedPurgeGeneration: expectedPurgeGeneration,
            context: context,
            dependencies: dependencies
        )
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
            return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
        }
        expireReplacementTombstones(
            items: items,
            sessions: sessions,
            context: pageContext
        )
        refreshSuggestedMatches(items: items, sessions: sessions)
        attempts.keepOnly(
            runs: Set(sessions.map(\.id)),
            items: Set(items.lazy.filter { !$0.isDeleted }.map(\.id))
        )

        guard WearableWorkoutInboxService
            .isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
            return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
        }
        guard revision == reviewRevision else {
            return PageResult(inserted: 0, observedChanges: 0, errorMessage: nil)
        }
        guard PersistenceSave.commit(pageContext, action: "sync cardio inbox") else {
            return PageResult(
                inserted: 0,
                observedChanges: 0,
                errorMessage: "The cardio inbox could not save its latest Health update."
            )
        }

        committed = true
        dependencies.attempts.save(attempts)
        dependencies.persistAnchor(changes.newAnchor)
        return PageResult(
            inserted: inserted,
            observedChanges: changes.added.count + changes.deleted.count,
            errorMessage: nil
        )
    }

    /// Keep a new install's inbox useful instead of filling it with years of
    /// historical Health workouts. The fixed cutoff still permits later
    /// updates and deletions for everything considered on the first scan.
    private static func scanCutoffDate() -> Date {
        let defaults = UserDefaults.standard
        let stored = defaults.double(forKey: firstScanDateKey)
        if stored > 0 {
            return Date(timeIntervalSince1970: stored)
        }
        let cutoff = Calendar.current.date(
            byAdding: .day,
            value: -initialLookbackDays,
            to: Date()
        ) ?? Date()
        defaults.set(cutoff.timeIntervalSince1970, forKey: firstScanDateKey)
        return cutoff
    }

    /// A wearable can add heart rate, calories or distance minutes after its workout, which
    /// Health does not report as a workout change. Keep checking while a recent one lacks them.
    private static func isAwaitingMetrics(in context: ModelContext, now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-48 * 60 * 60), dismissed = CardioWorkoutInboxItem.Status.dismissed.rawValue
        let recent = FetchDescriptor<CardioWorkoutInboxItem>(predicate: #Predicate {
            $0.endDate > cutoff && $0.statusRaw != dismissed && $0.healthDeletionObservedAt == nil
        })
        guard let items = try? context.fetch(recent) else { return true }
        return items.contains {
            $0.avgHeartRate == nil || $0.maxHeartRate == nil || $0.minHeartRate == nil ||
                $0.calories == nil || $0.distanceMeters <= 0
        }
    }

    private static func refreshMissingMetrics(
        attempts: inout CardioHealthAttempts,
        items: [CardioWorkoutInboxItem],
        sessions: [RunningSession],
        forceRefresh: Bool,
        expectedPurgeGeneration: Int,
        context: ModelContext,
        dependencies: SyncDependencies
    ) async {
        let now = dependencies.now()
        // Rows without a local attempt use the date older versions stored on them.
        func lastAttempt(_ item: CardioWorkoutInboxItem) -> Date? {
            attempts.itemDetails[item.id] ?? item.healthDetailsLastAttemptAt
        }
        let eligible = items.filter {
            let recent = now.timeIntervalSince($0.endDate) < 48 * 60 * 60
            let missing = $0.avgHeartRate == nil || $0.maxHeartRate == nil ||
                $0.minHeartRate == nil || $0.calories == nil ||
                ($0.avgHeartRate != nil && $0.metricSourceHealthWorkoutUUID == nil)
            return $0.status != .dismissed && $0.healthDeletionObservedAt == nil &&
                (missing || recent || forceRefresh) &&
                (forceRefresh || CardioHealthRefreshPolicy.isDue(
                    lastAttempt: lastAttempt($0), now: now,
                    interval: recent ? 15 * 60 : 24 * 60 * 60
                ))
        }
        let selectedIDs = CardioHealthRefreshPolicy.batchIDs(eligible.map {
            .init(id: $0.id, date: $0.endDate, lastAttempt: lastAttempt($0))
        }, limit: 10)

        for item in eligible where selectedIDs.contains(item.id) {
            guard WearableWorkoutInboxService
                .isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
                return
            }
            let details = await dependencies.details(item, .needed(by: linkedSession(for: item, in: sessions)))
            guard WearableWorkoutInboxService
                .isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
                return
            }
            attempts.itemDetails[item.id] = dependencies.now()
            guard item.healthDeletionObservedAt == nil,
                  item.status != .dismissed,
                  let details else { continue }
            applySyncDetails(details, to: item, sessions: sessions)
        }
    }

    private static func refreshImportedDistances(
        attempts: inout CardioHealthAttempts,
        items: [CardioWorkoutInboxItem],
        sessions: [RunningSession],
        forceRefresh: Bool,
        expectedPurgeGeneration: Int,
        context: ModelContext,
        dependencies: SyncDependencies
    ) async {
        let now = dependencies.now()
        func lastAttempt(_ session: RunningSession) -> Date? {
            attempts.runDistances[session.id] ?? session.healthDistanceLastAttemptAt
        }
        func lastAttempt(_ item: CardioWorkoutInboxItem) -> Date? {
            attempts.itemDistances[item.id] ?? item.healthDistanceLastAttemptAt
        }
        let candidates = sessions.filter {
            (forceRefresh || CardioHealthRefreshPolicy.isDue(lastAttempt: lastAttempt($0), now: now, interval: 24 * 60 * 60)) &&
            $0.healthWorkoutUUID.flatMap(UUID.init(uuidString:)) != nil &&
                ["running", "walking", "hiking", "cycling", "rowing"].contains($0.activityType)
        }
        let selectedIDs = CardioHealthRefreshPolicy.batchIDs(candidates.map {
            .init(id: $0.id, date: $0.date, lastAttempt: lastAttempt($0))
        }, limit: 50)
        let selected = candidates.filter { selectedIDs.contains($0.id) }
        var uuids = Set(selected.compactMap {
            $0.healthWorkoutUUID.flatMap(UUID.init(uuidString:))
        })
        let eligibleItems = items.filter {
            $0.status != .dismissed && $0.healthDeletionObservedAt == nil &&
                (forceRefresh || CardioHealthRefreshPolicy.isDue(lastAttempt: lastAttempt($0), now: now, interval: 24 * 60 * 60))
        }
        let itemIDs = CardioHealthRefreshPolicy.batchIDs(eligibleItems.map {
            .init(id: $0.id, date: $0.endDate, lastAttempt: lastAttempt($0))
        }, limit: 50)
        let selectedItems = eligibleItems.filter { itemIDs.contains($0.id) }
        for item in selectedItems {
            uuids.formUnion(knownHealthUUIDs(for: item).compactMap(UUID.init(uuidString:)))
        }
        let workouts = await dependencies.workouts(uuids)
        guard WearableWorkoutInboxService
            .isCurrentLocalDataPurgeGeneration(expectedPurgeGeneration, context: context) else {
            return
        }

        // Missing/deleted or temporarily unreadable workouts must not monopolize
        // the queue. They remain eligible for a later pass.
        let attemptedAt = dependencies.now()
        for session in selected { attempts.runDistances[session.id] = attemptedAt }
        for item in selectedItems { attempts.itemDistances[item.id] = attemptedAt }
        guard let workouts else { return }
        let workoutsByUUID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.uuid, $0) })
        for item in selectedItems where item.healthDeletionObservedAt == nil && item.status != .dismissed {
            let meters = knownHealthUUIDs(for: item).compactMap(UUID.init(uuidString:))
                .compactMap { workoutsByUUID[$0] }
                .map { HealthKitManager.recordedDistanceMeters(for: $0) }.max() ?? 0
            if meters > 0 { item.distanceMeters = meters }
            if let linkedID = item.linkedRunningSessionID,
               let session = uniqueSession(id: linkedID, in: sessions) {
                repairImportedDistance(from: item, on: session)
            }
        }
        for session in selected {
            guard let uuid = session.healthWorkoutUUID.flatMap(UUID.init(uuidString:)),
                  let workout = workoutsByUUID[uuid],
                  workout.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier else {
                continue
            }
            setImportedDistance(
                HealthKitManager.recordedDistanceMeters(for: workout),
                on: session
            )
        }
    }

    static func refreshSuggestedMatches(context: ModelContext) {
        guard let items = try? context.fetch(
            FetchDescriptor<CardioWorkoutInboxItem>()
        ), let sessions = try? context.fetch(
            FetchDescriptor<RunningSession>()
        ) else { return }

        refreshSuggestedMatches(items: items, sessions: sessions)
        _ = PersistenceSave.commit(context, action: "refresh cardio suggestions")
    }

    private static func refreshSuggestedMatches(
        items: [CardioWorkoutInboxItem],
        sessions: [RunningSession]
    ) {
        let pending = items.filter { $0.status == .pending && $0.healthDeletionObservedAt == nil }
        guard pending.count > 1 else {
            if let item = pending.first {
                item.suggestedRunningSessionID = suggestedSession(for: item, in: sessions)?.id
            }
            return
        }

        // Fixed time windows avoid calendar and daylight-saving boundaries. A match
        // can fall in this window or either neighbor. Keep the original order for ties.
        func bucket(_ date: Date) -> Double {
            floor(date.timeIntervalSinceReferenceDate / candidateWindow)
        }
        var offsets: [Double: [Int]] = [:]
        var idCounts: [UUID: Int] = [:]
        for (index, session) in sessions.enumerated() {
            idCounts[session.id, default: 0] += 1
            let key = bucket(session.date)
            if key.isFinite { offsets[key, default: []].append(index) }
        }
        for item in pending {
            let key = bucket(item.endDate)
            guard key.isFinite else {
                item.suggestedRunningSessionID = nil
                continue
            }
            let keys = Set([key - 1, key, key + 1])
            let nearby = keys.flatMap { offsets[$0] ?? [] }.sorted().map { sessions[$0] }
            let suggestion = suggestedSession(for: item, in: nearby)
            item.suggestedRunningSessionID = suggestion.flatMap { idCounts[$0.id] == 1 ? $0.id : nil }
        }
    }

    private static func sameActivity(_ a: String, _ b: String) -> Bool {
        a == b || (a == "stairStepper" && b == "stairClimbing") ||
            (a == "stairClimbing" && b == "stairStepper")
    }

    // Inbox links persist only a UUID, so a duplicated UUID cannot identify one physical row.
    static func uniqueSession(id: UUID?, in sessions: [RunningSession]) -> RunningSession? {
        guard let id else { return nil }
        var match: RunningSession?
        for session in sessions where session.id == id {
            guard match == nil else { return nil }
            match = session
        }
        return match
    }

    static func suggestedSession(
        for item: CardioWorkoutInboxItem,
        in sessions: [RunningSession]
    ) -> RunningSession? {
        let candidates = rankedCandidates(for: item, in: sessions)
            .filter { isConfidentMatch(item, $0) }
        guard let first = candidates.first else { return nil }
        if candidates.count > 1 {
            let firstScore = matchScore(item, first)
            let secondScore = matchScore(item, candidates[1])
            guard secondScore - firstScore >= 1.5 else { return nil }
        }
        return uniqueSession(id: first.id, in: sessions)
    }

    /// Every run `rankedCandidates` can accept. Loading more is costly: a row can carry its whole route.
    static func candidateDescriptor(for item: CardioWorkoutInboxItem) -> FetchDescriptor<RunningSession> {
        let start = item.endDate.addingTimeInterval(-candidateWindow), end = item.endDate.addingTimeInterval(candidateWindow)
        return FetchDescriptor(predicate: #Predicate { $0.date >= start && $0.date <= end },
                               sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    /// The runs suggested for these items.
    static func suggestionDescriptor(for items: [CardioWorkoutInboxItem]) -> FetchDescriptor<RunningSession> {
        let ids = items.compactMap(\.suggestedRunningSessionID)
        return FetchDescriptor(predicate: #Predicate { ids.contains($0.id) }, sortBy: [SortDescriptor(\.date, order: .reverse)])
    }

    static func rankedCandidates(
        for item: CardioWorkoutInboxItem,
        in sessions: [RunningSession]
    ) -> [RunningSession] {
        sessions
            .filter { session in
                guard sameActivity(session.activityType, item.activityType) else { return false }
                guard abs(session.date.timeIntervalSince(item.endDate)) <= candidateWindow else {
                    return false
                }
                if let metricUUID = session.metricSourceHealthWorkoutUUID,
                   !metricUUID.isEmpty,
                   !knownHealthUUIDs(for: item).contains(metricUUID) {
                    return false
                }
                return true
            }
            .sorted { matchScore(item, $0) < matchScore(item, $1) }
    }

    @discardableResult
    static func link(
        _ item: CardioWorkoutInboxItem,
        to session: RunningSession,
        context: ModelContext
    ) async -> Bool {
        await review(item, selected: session, context: context, details: { await loadDetails(for: item) }) != nil
    }

    static func createSession(
        from item: CardioWorkoutInboxItem,
        context: ModelContext
    ) async -> RunningSession? {
        await review(item, selected: nil, context: context, details: { await loadDetails(for: item) })
    }

    private static func canReview(_ item: CardioWorkoutInboxItem, in context: ModelContext) -> Bool {
        item.modelContext === context && !item.isDeleted &&
            item.statusRaw == CardioWorkoutInboxItem.Status.pending.rawValue && item.healthDeletionObservedAt == nil
    }

    private static func review(
        _ item: CardioWorkoutInboxItem,
        selected: RunningSession?,
        context: ModelContext,
        details: () async -> WorkoutDetails?,
        fetchSessions: (ModelContext) throws -> [RunningSession] = { try $0.fetch(FetchDescriptor<RunningSession>()) },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) async -> RunningSession? {
        let generation = WearableWorkoutInboxService.localDataPurgeGeneration
        guard WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(generation, context: context),
              canReview(item, in: context) else { return nil }
        let identifiers = knownHealthUUIDs(for: item)
        let metrics = await details()
        guard !Task.isCancelled,
              WearableWorkoutInboxService.isCurrentLocalDataPurgeGeneration(generation, context: context),
              canReview(item, in: context), knownHealthUUIDs(for: item) == identifiers,
              let sessions = try? fetchSessions(context) else { return nil }

        // Resolve all identities after the final suspension. Never pick the first restored copy.
        let existing = sessions.filter {
            $0.id == item.linkedRunningSessionID || !knownHealthUUIDs(for: $0).isDisjoint(with: identifiers)
        }
        guard existing.count <= 1, item.linkedRunningSessionID == nil || existing.first?.id == item.linkedRunningSessionID else { return nil }
        if let selected {
            guard selected.modelContext === context, !selected.isDeleted,
                  existing.isEmpty || existing.first === selected,
                  !rankedCandidates(for: item, in: [selected]).isEmpty else { return nil }
        }
        let target = selected ?? existing.first
        if let target {
            guard uniqueSession(id: target.id, in: sessions) === target else { return nil }
        }

        do {
            let session = try PersistenceSave.transaction(context, save: save) {
                if let metrics { apply(metrics, to: item) }
                let session: RunningSession
                if let target {
                    session = target
                    repairImportedDistance(from: item, on: session)
                } else {
                    let unit = UserDefaults.standard.string(forKey: "distanceUnit") ?? "mi"
                    session = RunningSession(
                        date: item.endDate,
                        distance: UnitConverter.distance(item.distanceMeters, from: "m", to: unit),
                        distanceUnit: unit,
                        duration: item.duration,
                        healthWorkoutUUID: item.healthWorkoutUUID,
                        activityType: item.activityType
                    )
                    context.insert(session)
                }
                applyHealthMetrics(from: item, details: metrics, to: session)
                item.status = .linked
                item.linkedRunningSessionID = session.id
                item.suggestedRunningSessionID = session.id
                return session
            }
            reviewRevision &+= 1
            return session
        } catch { return nil }
    }

    static func dismiss(_ item: CardioWorkoutInboxItem, context: ModelContext) -> Bool {
        guard canReview(item, in: context) else { return false }
        do {
            try PersistenceSave.transaction(context) {
                item.status = .dismissed
                item.suggestedRunningSessionID = nil
            }
            reviewRevision &+= 1
            return true
        } catch { return false }
    }

    /// The run a refresh saves this item's details to.
    private static func linkedSession(
        for item: CardioWorkoutInboxItem,
        in sessions: [RunningSession]
    ) -> RunningSession? {
        guard item.status == .linked else { return nil }
        return uniqueSession(id: item.linkedRunningSessionID, in: sessions)
    }

    /// Evaluates every Health representation before selecting the one with the
    /// richest real heart-rate series. Extended metrics are then loaded only
    /// from that selected representation.
    private static func loadDetails(
        for item: CardioWorkoutInboxItem,
        reading extra: ExtraReads = .metricsAndRoute
    ) async -> WorkoutDetails? {
        let preferredUUID = item.metricSourceHealthWorkoutUUID
        let primaryUUID = item.healthWorkoutUUID
        var representations: [WorkoutRepresentation] = []
        for uuid in knownHealthUUIDs(for: item).sorted() {
            if let representation = await loadRepresentation(for: uuid) {
                representations.append(representation)
            }
        }
        guard let selected = richestRepresentation(
            in: representations,
            preferredUUID: preferredUUID,
            primaryUUID: primaryUUID
        ) else { return nil }
        let distanceMeters = representations
            .map(\.distanceMeters)
            .filter { $0.isFinite && $0 > 0 }
            .max() ?? 0
        return await loadDetails(
            for: selected,
            distanceMeters: distanceMeters,
            reading: extra
        )
    }

    private static func loadRepresentation(
        for uuid: String
    ) async -> WorkoutRepresentation? {
        guard let workout = try? await HealthKitManager.shared
            .workoutForUUID(uuid) else { return nil }
        async let energy = try? HealthKitManager.shared.activeEnergyKilocalories(for: workout)
        async let pulse = try? HealthKitManager.shared.heartRateSummary(for: workout)
        let calories = positive(await energy)
        let heartRate = await pulse ?? emptyHeartRateSummary
        return WorkoutRepresentation(
            healthWorkoutUUID: uuid,
            workout: workout,
            sourceName: workout.sourceRevision.source.name,
            sourceBundleIdentifier:
                workout.sourceRevision.source.bundleIdentifier,
            distanceMeters: HealthKitManager.recordedDistanceMeters(
                for: workout
            ),
            calories: calories,
            heartRate: heartRate
        )
    }

    private static func richestRepresentation(
        in representations: [WorkoutRepresentation],
        preferredUUID: String?,
        primaryUUID: String
    ) -> WorkoutRepresentation? {
        representations.max { first, second in
            representationIsRicher(
                second,
                than: first,
                preferredUUID: preferredUUID,
                primaryUUID: primaryUUID
            )
        }
    }

    private static func representationIsRicher(
        _ candidate: WorkoutRepresentation,
        than current: WorkoutRepresentation,
        preferredUUID: String?,
        primaryUUID: String
    ) -> Bool {
        let candidateFields = heartRateFieldCount(candidate.heartRate)
        let currentFields = heartRateFieldCount(current.heartRate)
        if candidateFields != currentFields {
            return candidateFields > currentFields
        }
        if candidate.heartRate.sampleCount != current.heartRate.sampleCount {
            return candidate.heartRate.sampleCount > current.heartRate.sampleCount
        }
        if candidate.heartRate.coveredDuration != current.heartRate.coveredDuration {
            return candidate.heartRate.coveredDuration > current.heartRate.coveredDuration
        }
        let candidateIsOura = candidate.heartRate.hasValues &&
            isRecognizedOuraSource(
                name: candidate.sourceName,
                bundleIdentifier: candidate.sourceBundleIdentifier
            )
        let currentIsOura = current.heartRate.hasValues &&
            isRecognizedOuraSource(
                name: current.sourceName,
                bundleIdentifier: current.sourceBundleIdentifier
            )
        if candidateIsOura != currentIsOura { return candidateIsOura }
        let candidateIsPreferred = candidate.healthWorkoutUUID == preferredUUID
        let currentIsPreferred = current.healthWorkoutUUID == preferredUUID
        if candidateIsPreferred != currentIsPreferred { return candidateIsPreferred }
        let candidateIsPrimary = candidate.healthWorkoutUUID == primaryUUID
        let currentIsPrimary = current.healthWorkoutUUID == primaryUUID
        if candidateIsPrimary != currentIsPrimary { return candidateIsPrimary }
        if (candidate.calories != nil) != (current.calories != nil) {
            return candidate.calories != nil
        }
        return candidate.healthWorkoutUUID < current.healthWorkoutUUID
    }

    private static func isRecognizedOuraSource(
        name: String?,
        bundleIdentifier: String?
    ) -> Bool {
        let bundle = normalized(bundleIdentifier)
        let name = normalized(name)
        return bundle.hasPrefix("com.ouraring.") ||
            name == "oura" || name == "oura ring"
    }

    private static func heartRateFieldCount(
        _ summary: HealthKitManager.WorkoutHeartRateSummary
    ) -> Int {
        (summary.average == nil ? 0 : 1) +
            (summary.maximum == nil ? 0 : 1) +
            (summary.minimum == nil ? 0 : 1)
    }

    private static func loadDetails(
        for representation: WorkoutRepresentation,
        distanceMeters: Double,
        reading extra: ExtraReads
    ) async -> WorkoutDetails {
        guard extra != .none else {
            return WorkoutDetails(
                healthWorkoutUUID: representation.healthWorkoutUUID,
                sourceName: representation.sourceName,
                sourceBundleIdentifier: representation.sourceBundleIdentifier,
                distanceMeters: distanceMeters,
                calories: representation.calories,
                heartRate: representation.heartRate
            )
        }
        let workout = representation.workout
        // Independent reads of one workout, so wait for the slowest instead of the sum.
        async let steps = try? HealthKitManager.shared.cadenceStats(for: workout)
        async let avgStrideLength = try? HealthKitManager.shared.averageStrideLength(for: workout)
        async let verticalOscillation = try? HealthKitManager.shared.averageVerticalOscillation(for: workout)
        async let groundContactTime = try? HealthKitManager.shared.averageGroundContactTime(for: workout)
        async let avgPower = try? HealthKitManager.shared.averagePower(for: workout)
        async let maxPower = try? HealthKitManager.shared.maxPower(for: workout)

        var routeData: Data?
        var elevation: (ascent: Double, descent: Double, min: Double, max: Double)?
        if extra == .metricsAndRoute,
           let locations = try? await HealthKitManager.shared.routeLocations(for: workout),
           !locations.isEmpty {
            let reduced = RunTracker.downsampleRouteForStorage(locations, maxPoints: 1_200, minDistance: 0)
            let coordinates = reduced.map {
                RunCoordinate(
                    latitude: $0.coordinate.latitude,
                    longitude: $0.coordinate.longitude,
                    altitude: $0.altitude,
                    timestamp: $0.timestamp
                )
            }
            routeData = try? JSONEncoder().encode(coordinates)
            elevation = ElevationCalculator.calculateElevationMetrics(from: coordinates)
        }

        let cadence = await steps
        return await WorkoutDetails(
            healthWorkoutUUID: representation.healthWorkoutUUID,
            sourceName: representation.sourceName,
            sourceBundleIdentifier: representation.sourceBundleIdentifier,
            distanceMeters: distanceMeters,
            calories: representation.calories,
            heartRate: representation.heartRate,
            avgCadence: cadence?.average,
            maxCadence: cadence?.maximum,
            avgStrideLength: avgStrideLength,
            verticalOscillation: verticalOscillation,
            groundContactTime: groundContactTime,
            avgPower: avgPower,
            maxPower: maxPower,
            routeData: routeData,
            elevation: elevation
        )
    }

    private static func applySyncDetails(
        _ details: WorkoutDetails?,
        to item: CardioWorkoutInboxItem,
        sessions: [RunningSession]
    ) {
        if let details { apply(details, to: item) }
        guard item.status == .linked,
              let session = uniqueSession(id: item.linkedRunningSessionID, in: sessions) else { return }
        repairImportedDistance(from: item, on: session)
        applyHealthMetrics(from: item, details: details, to: session)
    }

    private static func applyHealthMetrics(
        from item: CardioWorkoutInboxItem,
        details: WorkoutDetails?,
        to session: RunningSession
    ) {
        if let details { apply(details, to: session) }
        if let calories = positive(item.calories) { session.calories = calories }
        if let value = item.avgHeartRate { session.avgHeartRate = value }
        if let value = item.maxHeartRate { session.maxHeartRate = value }
        if let value = item.minHeartRate { session.minHeartRate = value }
        // Exclude UUIDs that merge rejected, including stale sync versions.
        applyHealthIdentity(from: item, to: session)
    }

    /// Correct only sessions whose canonical workout is one of this inbox
    /// item's Health representations. Linking a wearable to a locally tracked
    /// activity must enrich it without replacing its locally measured distance.
    private static func repairImportedDistance(
        from item: CardioWorkoutInboxItem,
        on session: RunningSession
    ) {
        guard item.distanceMeters > 0,
              let canonicalUUID = session.healthWorkoutUUID,
              knownHealthUUIDs(for: item).contains(canonicalUUID) else {
            return
        }
        setImportedDistance(item.distanceMeters, on: session)
    }

    private static func setImportedDistance(
        _ distanceMeters: Double,
        on session: RunningSession
    ) {
        guard distanceMeters.isFinite, distanceMeters > 0 else { return }
        let currentMeters = HealthKitManager.metersFor(
            distance: session.distance,
            unit: session.distanceUnit
        )
        guard distanceMeters > currentMeters else { return }
        session.distance = UnitConverter.distance(distanceMeters, from: "m", to: session.distanceUnit)
    }

    /// Copies wearable identities without changing `healthWorkoutUUID`, which
    /// remains the canonical Pace/local Health workout used for deletion.
    private static func applyHealthIdentity(
        from item: CardioWorkoutInboxItem,
        to session: RunningSession
    ) {
        let known = knownHealthUUIDs(for: item)
        for uuid in known { addHealthUUID(uuid, to: session) }
        let metricUUID = item.metricSourceHealthWorkoutUUID.flatMap {
            known.contains($0) ? $0 : nil
        } ?? item.healthWorkoutUUID
        session.metricSourceHealthWorkoutUUID = metricUUID
        session.healthMetricSourceName =
            metricUUID == item.metricSourceHealthWorkoutUUID
                ? (item.metricSourceName ?? item.sourceName)
                : item.sourceName
    }

    private static func apply(
        _ details: WorkoutDetails,
        to item: CardioWorkoutInboxItem
    ) {
        if details.distanceMeters > 0 {
            item.distanceMeters = details.distanceMeters
        }
        if let value = details.calories { item.calories = value }
        guard details.heartRate.hasValues else { return }
        item.avgHeartRate = details.heartRate.average
        item.maxHeartRate = details.heartRate.maximum
        item.minHeartRate = details.heartRate.minimum
        item.metricSourceHealthWorkoutUUID = details.healthWorkoutUUID
        item.metricSourceName = details.sourceName
        item.metricSourceBundleIdentifier = details.sourceBundleIdentifier
    }

    private static func apply(_ details: WorkoutDetails, to session: RunningSession) {
        if let value = details.calories { session.calories = value }
        if let value = details.heartRate.average { session.avgHeartRate = value }
        if let value = details.heartRate.maximum { session.maxHeartRate = value }
        if let value = details.heartRate.minimum { session.minHeartRate = value }
        if let value = details.avgCadence { session.avgCadence = value }
        if let value = details.maxCadence { session.maxCadence = value }
        if let value = details.avgStrideLength { session.avgStrideLength = value }
        if let value = details.verticalOscillation { session.verticalOscillation = value }
        if let value = details.groundContactTime { session.groundContactTime = value }
        if let value = details.avgPower { session.avgPower = value }
        if let value = details.maxPower { session.maxPower = value }
        if session.locations.isEmpty,
           let routeData = details.routeData,
           !routeData.isEmpty {
            session.locations = routeData
        }
        if let elevation = details.elevation {
            if session.totalAscent == nil { session.totalAscent = elevation.ascent }
            if session.totalDescent == nil { session.totalDescent = elevation.descent }
            if session.minElevation == nil { session.minElevation = elevation.min }
            if session.maxElevation == nil { session.maxElevation = elevation.max }
        }
    }

    private static func reconcileDeletions(
        _ deletedUUIDs: [String],
        items: [CardioWorkoutInboxItem],
        sessions: [RunningSession]
    ) {
        let deletedSet = Set(deletedUUIDs)
        guard !deletedSet.isEmpty else { return }

        for item in items {
            let known = knownHealthUUIDs(for: item)
            let remaining = known.subtracting(deletedSet)
            guard remaining.count != known.count else { continue }

            if remaining.isEmpty {
                item.healthDeletionObservedAt = item.healthDeletionObservedAt ?? Date()
            } else {
                setKnownHealthUUIDs(remaining, on: item)
                if let metricUUID = item.metricSourceHealthWorkoutUUID,
                   !remaining.contains(metricUUID) {
                    item.metricSourceHealthWorkoutUUID = nil
                    item.metricSourceName = nil
                    item.metricSourceBundleIdentifier = nil
                }
                item.healthDeletionObservedAt = nil
            }
        }

        // Re-apply each surviving linked inbox identity after pruning deleted
        // aliases. This keeps a replacement as the metric source even when its
        // superseded UUID is deleted in the same anchored-query page.
        for item in items where item.healthDeletionObservedAt == nil {
            guard item.status == .linked,
                  let linkedID = item.linkedRunningSessionID,
                  let session = uniqueSession(id: linkedID, in: sessions) else {
                continue
            }
            applyHealthIdentity(from: item, to: session)
        }

        for session in sessions {
            if let uuid = session.healthWorkoutUUID,
               deletedSet.contains(uuid) {
                session.healthWorkoutUUID = nil
            }
            if let uuid = session.metricSourceHealthWorkoutUUID,
               deletedSet.contains(uuid) {
                session.metricSourceHealthWorkoutUUID = nil
            }
            let remaining = knownHealthUUIDs(for: session).subtracting(deletedSet)
            session.linkedHealthWorkoutUUIDsRaw = remaining.sorted().joined(separator: "\n")
        }
    }

    private static func expireReplacementTombstones(
        items: [CardioWorkoutInboxItem],
        sessions: [RunningSession],
        context: ModelContext
    ) {
        let cutoff = Date().addingTimeInterval(-replacementGracePeriod)
        for item in items {
            guard let deletedAt = item.healthDeletionObservedAt,
                  deletedAt <= cutoff else { continue }
            if let linkedID = item.linkedRunningSessionID,
               let session = uniqueSession(id: linkedID, in: sessions),
               session.metricSourceHealthWorkoutUUID == item.healthWorkoutUUID {
                session.metricSourceHealthWorkoutUUID = nil
            }
            context.delete(item)
        }
    }

    private static func sameLogicalWorkout(
        _ first: CardioWorkoutInboxItem,
        _ second: CardioWorkoutInboxItem
    ) -> Bool {
        let firstSource = stableSourceIdentity(
            name: first.sourceName,
            bundleIdentifier: first.sourceBundleIdentifier
        )
        let secondSource = stableSourceIdentity(
            name: second.sourceName,
            bundleIdentifier: second.sourceBundleIdentifier
        )
        let sameSource = !firstSource.isEmpty && firstSource == secondSource
        let firstSync = normalized(first.healthSyncIdentifier)
        let secondSync = normalized(second.healthSyncIdentifier)
        let firstExternal = normalized(first.healthExternalUUID)
        let secondExternal = normalized(second.healthExternalUUID)

        if sameSource {
            if !firstSync.isEmpty, !secondSync.isEmpty, firstSync != secondSync {
                return false
            }
            if !firstExternal.isEmpty,
               !secondExternal.isEmpty,
               firstExternal != secondExternal {
                return false
            }
            if !firstSync.isEmpty && firstSync == secondSync { return true }
            if !firstExternal.isEmpty && firstExternal == secondExternal {
                return true
            }
        }

        return sameActivity(first.activityType, second.activityType) &&
            abs(first.startDate.timeIntervalSince(second.startDate)) <= fingerprintDateTolerance &&
            abs(first.endDate.timeIntervalSince(second.endDate)) <= fingerprintDateTolerance &&
            abs(first.duration - second.duration) <= fingerprintDurationTolerance &&
            (first.distanceMeters <= 0 || second.distanceMeters <= 0 ||
                abs(first.distanceMeters - second.distanceMeters) <= fingerprintDistanceToleranceMeters)
    }

    private static func merge(
        _ candidate: CardioWorkoutInboxItem,
        into item: CardioWorkoutInboxItem
    ) {
        var versionLedger = syncVersionLedger(item.healthSyncVersionsByStableIdentityRaw)
        let itemIdentityKeys = syncVersionIdentityKeys(for: item)
        recordSyncVersion(item.healthSyncVersion, keys: itemIdentityKeys, in: &versionLedger)
        let candidateIdentityKeys = syncVersionIdentityKeys(for: candidate)
        let previousMaximum = candidateIdentityKeys.compactMap {
            versionLedger[$0]
        }.max()
        let candidateIsOlderRevision = previousMaximum != nil &&
            (candidate.healthSyncVersion == nil ||
                candidate.healthSyncVersion! < previousMaximum!)
        item.healthSyncVersionsByStableIdentityRaw =
            encodedSyncVersionLedger(versionLedger)

        // Anchored queries may replay an older representation after a newer
        // replacement. Ignore it completely so it cannot overwrite metrics or
        // clear the replacement tombstone for the current record.
        guard !candidateIsOlderRevision else { return }

        let candidateSharesPrimaryIdentity =
            !itemIdentityKeys.isDisjoint(with: candidateIdentityKeys)
        let candidateIsNewerRevision = candidateSharesPrimaryIdentity &&
            candidate.healthSyncVersion != nil &&
            (item.healthSyncVersion == nil ||
                candidate.healthSyncVersion! > item.healthSyncVersion!)
        recordSyncVersion(candidate.healthSyncVersion, keys: candidateIdentityKeys, in: &versionLedger)
        item.healthSyncVersionsByStableIdentityRaw =
            encodedSyncVersionLedger(versionLedger)
        var identifiers = knownHealthUUIDs(for: item)
        identifiers.formUnion(knownHealthUUIDs(for: candidate))
        let candidateHasRicherHeartRate = item.avgHeartRate == nil && candidate.avgHeartRate != nil
        setKnownHealthUUIDs(
            identifiers,
            on: item,
            preferredPrimary: candidateIsNewerRevision ||
                item.healthDeletionObservedAt != nil
                ? candidate.healthWorkoutUUID
                : item.healthWorkoutUUID
        )

        if candidateIsNewerRevision ||
            item.healthDeletionObservedAt != nil {
            item.startDate = candidate.startDate
            item.endDate = candidate.endDate
            item.activityType = candidate.activityType
            item.distanceMeters = candidate.distanceMeters
            item.duration = candidate.duration
            item.sourceName = candidate.sourceName
            item.sourceBundleIdentifier = candidate.sourceBundleIdentifier
            item.healthSyncIdentifier = candidate.healthSyncIdentifier
            item.healthSyncVersion = candidate.healthSyncVersion
            item.healthExternalUUID = candidate.healthExternalUUID
        }
        if candidateIsNewerRevision || item.calories == nil,
           let value = candidate.calories {
            item.calories = value
        }
        if candidateIsNewerRevision || candidateHasRicherHeartRate {
            if let value = candidate.avgHeartRate { item.avgHeartRate = value }
            if let value = candidate.maxHeartRate { item.maxHeartRate = value }
            if let value = candidate.minHeartRate { item.minHeartRate = value }
            if candidate.avgHeartRate != nil {
                item.metricSourceHealthWorkoutUUID =
                    candidate.metricSourceHealthWorkoutUUID ??
                    candidate.healthWorkoutUUID
                item.metricSourceName =
                    candidate.metricSourceName ?? candidate.sourceName
                item.metricSourceBundleIdentifier =
                    candidate.metricSourceBundleIdentifier ??
                    candidate.sourceBundleIdentifier
            }
        }
        item.healthDeletionObservedAt = nil
    }

    private static func recordCurrentSyncVersion(
        on item: CardioWorkoutInboxItem
    ) {
        var ledger = syncVersionLedger(item.healthSyncVersionsByStableIdentityRaw)
        recordSyncVersion(item.healthSyncVersion, keys: syncVersionIdentityKeys(for: item), in: &ledger)
        item.healthSyncVersionsByStableIdentityRaw =
            encodedSyncVersionLedger(ledger)
    }

    private static func recordSyncVersion(_ version: Int?, keys: Set<String>, in ledger: inout [String: Int]) {
        guard let version else { return }
        for key in keys {
            ledger[key] = max(ledger[key] ?? Int.min, version)
        }
    }

    private static func syncVersionIdentityKeys(for item: CardioWorkoutInboxItem) -> Set<String> {
        let source = stableSourceIdentity(name: item.sourceName, bundleIdentifier: item.sourceBundleIdentifier)
        guard !source.isEmpty else { return [] }

        var keys = Set<String>()
        let sync = normalized(item.healthSyncIdentifier)
        if !sync.isEmpty {
            keys.insert(stableIdentityKey(source: source, kind: "sync", value: sync))
        }
        let external = normalized(item.healthExternalUUID)
        if !external.isEmpty {
            keys.insert(
                stableIdentityKey(
                    source: source,
                    kind: "external",
                    value: external
                )
            )
        }
        return keys
    }

    private static func stableSourceIdentity(
        name: String?,
        bundleIdentifier: String?
    ) -> String {
        let bundle = normalized(bundleIdentifier)
        return bundle.isEmpty ? normalized(name) : bundle
    }

    private static func stableIdentityKey(
        source: String,
        kind: String,
        value: String
    ) -> String {
        [source, kind, value]
            .map { "\($0.utf8.count):\($0)" }
            .joined()
    }

    static func syncVersionLedger(_ raw: String?) -> [String: Int] {
        guard let data = raw?.data(using: .utf8), !data.isEmpty else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    static func encodedSyncVersionLedger(
        _ ledger: [String: Int]
    ) -> String {
        guard !ledger.isEmpty else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(ledger) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func isConfidentMatch(
        _ item: CardioWorkoutInboxItem,
        _ session: RunningSession
    ) -> Bool {
        let endDifference = abs(session.date.timeIntervalSince(item.endDate))
        let durationDifference = abs(session.duration - item.duration)
        let start = session.date.addingTimeInterval(-session.duration)
        let startDifference = abs(start.timeIntervalSince(item.startDate))
        let sessionMeters = HealthKitManager.metersFor(
            distance: session.distance,
            unit: session.distanceUnit
        )
        let distanceDifference = abs(sessionMeters - item.distanceMeters)

        guard endDifference <= 10 * 60,
              startDifference <= 10 * 60,
              durationDifference <= max(5 * 60, item.duration * 0.2) else {
            return false
        }
        if sessionMeters > 0 && item.distanceMeters > 0 {
            return distanceDifference <= max(400, item.distanceMeters * 0.2)
        }
        return true
    }

    private static func matchScore(
        _ item: CardioWorkoutInboxItem,
        _ session: RunningSession
    ) -> Double {
        let sessionMeters = HealthKitManager.metersFor(
            distance: session.distance,
            unit: session.distanceUnit
        )
        let endMinutes = abs(session.date.timeIntervalSince(item.endDate)) / 60
        let durationMinutes = abs(session.duration - item.duration) / 60
        let distanceHundreds = abs(sessionMeters - item.distanceMeters) / 100
        return endMinutes + durationMinutes + min(distanceHundreds, 20)
    }

    static func knownHealthUUIDs(for item: CardioWorkoutInboxItem) -> Set<String> {
        var identifiers = Set(
            item.alternateHealthWorkoutUUIDsRaw
                .split(whereSeparator: \.isNewline)
                .map(String.init)
        )
        if !item.healthWorkoutUUID.isEmpty {
            identifiers.insert(item.healthWorkoutUUID)
        }
        return identifiers
    }

    static func knownHealthUUIDs(for session: RunningSession) -> Set<String> {
        var identifiers = Set(
            session.linkedHealthWorkoutUUIDsRaw
                .split(whereSeparator: \.isNewline)
                .map(String.init)
        )
        if let uuid = session.healthWorkoutUUID, !uuid.isEmpty {
            identifiers.insert(uuid)
        }
        if let uuid = session.metricSourceHealthWorkoutUUID, !uuid.isEmpty {
            identifiers.insert(uuid)
        }
        return identifiers
    }

    static func setKnownHealthUUIDs(
        _ identifiers: Set<String>,
        on item: CardioWorkoutInboxItem,
        preferredPrimary: String? = nil
    ) {
        let cleaned = Set(identifiers.filter { !$0.isEmpty })
        guard !cleaned.isEmpty else { return }
        let primary: String
        if let preferredPrimary, cleaned.contains(preferredPrimary) {
            primary = preferredPrimary
        } else if cleaned.contains(item.healthWorkoutUUID) {
            primary = item.healthWorkoutUUID
        } else {
            primary = cleaned.sorted().first!
        }
        item.healthWorkoutUUID = primary
        item.alternateHealthWorkoutUUIDsRaw = cleaned
            .subtracting([primary])
            .sorted()
            .joined(separator: "\n")
    }

    private static func addHealthUUID(_ uuid: String, to session: RunningSession) {
        guard !uuid.isEmpty else { return }
        var identifiers = knownHealthUUIDs(for: session)
        identifiers.insert(uuid)
        session.linkedHealthWorkoutUUIDsRaw = identifiers.sorted().joined(separator: "\n")
    }

    private static func activityKey(for type: HKWorkoutActivityType) -> String? {
        switch type {
        case .running: return "running"
        case .walking: return "walking"
        case .hiking: return "hiking"
        case .cycling: return "cycling"
        case .rowing: return "rowing"
        case .elliptical: return "elliptical"
        case .stairClimbing: return "stairClimbing"
        default: return nil
        }
    }

    static func activityDisplayName(for key: String) -> String {
        switch key {
        case "running": return "Run"
        case "walking": return "Walk"
        case "hiking": return "Hike"
        case "cycling": return "Ride"
        case "rowing": return "Row"
        case "elliptical": return "Elliptical"
        case "stairClimbing", "stairStepper": return "Stair Climb"
        default: return "Cardio Activity"
        }
    }

    static func activityIcon(for key: String) -> String {
        switch key {
        case "walking": return "figure.walk"
        case "hiking": return "figure.hiking"
        case "cycling": return "figure.outdoor.cycle"
        case "rowing": return "figure.rower"
        case "elliptical": return "figure.elliptical"
        case "stairClimbing", "stairStepper": return "figure.stair.stepper"
        default: return "figure.run"
        }
    }

    private static var emptyHeartRateSummary: HealthKitManager.WorkoutHeartRateSummary {
        .init(average: nil, maximum: nil, minimum: nil)
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value > 0 else { return nil }
        return value
    }

    private static func normalized(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }

    private static func normalizedMetadataString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func metadataInt(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        return value as? Int
    }
}

#if DEBUG
extension CardioWorkoutInboxService {
    static func checkReviewTransactions() async throws {
        func require(_ condition: Bool, _ description: String) throws {
            if !condition {
                throw NSError(domain: "CardioReview", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
            }
        }
        let store = try ModelContainer(for: RunningSession.self, CardioWorkoutInboxItem.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = store.mainContext
        let end = Date()
        let item = CardioWorkoutInboxItem(
            healthWorkoutUUID: UUID().uuidString, startDate: end.addingTimeInterval(-300),
            endDate: end, activityType: "stairClimbing", distanceMeters: 300, duration: 300, calories: 80
        )
        context.insert(item)
        try context.save()
        let readFailure = await review(item, selected: nil, context: context, details: { nil },
                                       fetchSessions: { _ in throw CocoaError(.fileReadUnknown) })
        try require(readFailure == nil && !context.hasChanges, "a failed duplicate lookup must not insert")
        let writeFailure = await review(item, selected: nil, context: context, details: { nil },
                                        save: { _ in throw CocoaError(.fileWriteUnknown) })
        try require(writeFailure == nil && !context.hasChanges && item.status == .pending &&
                    item.linkedRunningSessionID == nil && item.suggestedRunningSessionID == nil,
                    "a failed import must roll back stored and displayed links")
        let run = RunningSession(date: end, distance: 250, distanceUnit: "m", duration: 300,
                                 healthWorkoutUUID: item.healthWorkoutUUID, activityType: "stairStepper")
        context.insert(run)
        try context.save()
        let reopened = ModelContext(store)
        let saved = try reopened.fetch(FetchDescriptor<RunningSession>())
        let inbox = try reopened.fetch(FetchDescriptor<CardioWorkoutInboxItem>())
        try require(saved.count == 1 && saved.first?.id == run.id && inbox.first?.status == .pending,
                    "unrelated save must not commit a failed import")
        try require(suggestedSession(for: item, in: [run]) === run, "stair alias and meter distance match")
        let other = RunningSession(id: run.id, date: end, distance: 5, duration: 60, activityType: "walking")
        context.insert(other)
        try context.save()
        try require(suggestedSession(for: item, in: [run, other]) == nil, "ambiguous suggestion is hidden")
        let ambiguous = await review(item, selected: run, context: context, details: { nil })
        try require(ambiguous == nil && item.status == .pending, "ambiguous link rejected")
        context.delete(other)
        try context.save()
        let failedLink = await review(item, selected: run, context: context, details: { nil },
                                      save: { _ in throw CocoaError(.fileWriteUnknown) })
        try require(failedLink == nil && run.distance == 250 && run.calories == nil && item.status == .pending,
                    "failed link leaves both records unchanged")
        let linked = await review(item, selected: nil, context: context, details: { nil })
        try require(linked === run && run.distance == 300 && run.distanceUnit == "m" && item.status == .linked,
                    "reusing a Health session repairs distance in its original unit")
        let lateItem = CardioWorkoutInboxItem(healthWorkoutUUID: UUID().uuidString,
            startDate: end.addingTimeInterval(-300), endDate: end, activityType: "running", distanceMeters: 100, duration: 300)
        context.insert(lateItem)
        try context.save()
        let late = await review(lateItem, selected: nil, context: context, details: {
            _ = dismiss(lateItem, context: context)
            return nil
        })
        try require(late == nil && lateItem.status == .dismissed, "a late Health result must not undo dismissal")
    }
}
#endif
