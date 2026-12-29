import Foundation
import Observation
import WatchConnectivity
import WatchKit

/// Moves finished workouts to iPhone and pulls templates and recent weights back.
/// A workout only counts as synced once iPhone acknowledges its ID; delivery alone isn't enough.
@MainActor
@Observable
final class WatchSessionClient: NSObject {
    private(set) var isSupported = WCSession.isSupported()
    private(set) var activationState: WCSessionActivationState = .notActivated
    private(set) var isReachable = false
    private(set) var isCompanionAppInstalled = false
    private(set) var isRequestingContext = false
    private(set) var lastContextSyncDate: Date?
    private(set) var lastPushMessage: String?

    @ObservationIgnored private let store: WatchWorkoutStore
    /// Live sends by workout ID. The attempt ID keeps a late timeout or error from ending a newer send.
    @ObservationIgnored private var inFlight: [UUID: UUID] = [:]
    @ObservationIgnored private var isActivating = false
    @ObservationIgnored private var lastContextRequestAt: Date?

    private static let replyTimeout: Duration = .seconds(20)

    init(store: WatchWorkoutStore) {
        self.store = store
        super.init()
        lastContextSyncDate = store.companionContext?.updatedAt
    }

    func start() {
        guard isSupported else { return }
        WCSession.default.delegate = self
        activate()
    }

    func appDidBecomeActive() {
        refreshSessionState()
        pushAllPendingWorkouts()
        if lastContextRequestAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
            requestCompanionContext()
        }
    }

    /// Keeps a background wake alive until WatchConnectivity has delivered what it woke the app for.
    func finishBackgroundDelivery() async {
        guard isSupported else { return }
        for _ in 0..<40 {
            let session = WCSession.default
            if session.activationState == .activated, !session.hasContentPending { break }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
    }

    // MARK: Pushing

    func pushAllPendingWorkouts() {
        guard ensureActivated() else { return }
        for workout in store.unsyncedWorkouts.sorted(by: { $0.payload.startedAt < $1.payload.startedAt }) {
            pushWorkout(workout.payload)
        }
    }

    func pushWorkout(_ workout: WatchWorkoutPayload) {
        guard inFlight[workout.id] == nil else { return }
        guard ensureActivated() else {
            lastPushMessage = "Saved. Will push when connected to iPhone."
            return
        }
        let message: [String: Any]
        do {
            message = try WatchWireCodec.encode(workout, kind: .workoutPush)
        } catch {
            store.markPending(workoutID: workout.id, error: "Couldn’t prepare this workout to send.")
            lastPushMessage = "Couldn’t prepare “\(workout.title)” to send."
            return
        }
        if WCSession.default.isReachable {
            send(message, workout: workout)
        } else {
            queue(message, workout: workout)
        }
    }

    /// Stops a queued delivery, for example when its workout is deleted on Watch.
    func cancelQueuedTransfers(for workoutIDs: [UUID]) {
        guard isSupported else { return }
        let ids = Set(workoutIDs)
        for transfer in WCSession.default.outstandingUserInfoTransfers {
            if let id = Self.workoutID(in: transfer.userInfo), ids.contains(id) { transfer.cancel() }
        }
    }

    private func send(_ message: [String: Any], workout: WatchWorkoutPayload) {
        let attempt = UUID()
        inFlight[workout.id] = attempt
        store.markSyncing(workoutID: workout.id)
        lastPushMessage = "Pushing “\(workout.title)”…"

        // WatchConnectivity calls back off the main thread, so these must not inherit main-actor isolation.
        WCSession.default.sendMessage(message, replyHandler: { @Sendable [weak self] reply in
            let ack = WatchWireCodec.decode(WatchSyncAck.self, from: reply, expectedKind: .workoutAck)
            Task { @MainActor in
                guard let self else { return }
                if let ack { self.handle(ack) }
                // No acknowledgment for this ID means iPhone hasn't stored it yet, so leave a queued copy behind.
                if ack?.workoutIDs.contains(workout.id) != true { self.fallBackToQueue(workout, attempt: attempt) }
            }
        }, errorHandler: { @Sendable [weak self] _ in
            Task { @MainActor in self?.fallBackToQueue(workout, attempt: attempt) }
        })

        Task { [weak self] in
            try? await Task.sleep(for: Self.replyTimeout)
            self?.fallBackToQueue(workout, attempt: attempt)
        }
    }

    private func fallBackToQueue(_ workout: WatchWorkoutPayload, attempt: UUID) {
        guard inFlight[workout.id] == attempt else { return }
        inFlight[workout.id] = nil
        guard store.unsyncedWorkouts.contains(where: { $0.id == workout.id }) else { return }
        guard let message = try? WatchWireCodec.encode(workout, kind: .workoutPush) else { return }
        queue(message, workout: workout)
    }

    private func queue(_ message: [String: Any], workout: WatchWorkoutPayload) {
        let session = WCSession.default
        store.markPending(workoutID: workout.id)
        guard session.isCompanionAppInstalled else {
            lastPushMessage = "Saved on Watch. Install Pace & Plates on your iPhone to sync."
            return
        }
        let isQueued = session.outstandingUserInfoTransfers.contains {
            Self.workoutID(in: $0.userInfo) == workout.id
        }
        if !isQueued { session.transferUserInfo(message) }
        lastPushMessage = "Queued. Will push when connected to iPhone."
    }

    // MARK: Pulling

    func requestCompanionContext() {
        guard ensureActivated() else { return }
        guard WCSession.default.isReachable else {
            isRequestingContext = false
            return
        }
        lastContextRequestAt = Date()
        isRequestingContext = true
        WCSession.default.sendMessage(WatchWireCodec.encodeRequestContext(), replyHandler: { @Sendable [weak self] reply in
            let context = WatchWireCodec.decode(WatchCompanionContext.self, from: reply, expectedKind: .companionContext)
            Task { @MainActor in
                self?.isRequestingContext = false
                if let context { self?.handle(context) }
            }
        }, errorHandler: { @Sendable [weak self] _ in
            Task { @MainActor in self?.isRequestingContext = false }
        })
    }

    // MARK: Receiving

    private func handle(_ ack: WatchSyncAck) {
        for id in ack.workoutIDs { inFlight[id] = nil }
        cancelQueuedTransfers(for: ack.workoutIDs)
        let confirmed = store.markSynced(workoutIDs: ack.workoutIDs, at: ack.receivedAt)
        guard confirmed > 0 else { return }
        lastPushMessage = confirmed == 1 ? "Workout synced to iPhone." : "\(confirmed) workouts synced to iPhone."
        if inFlight.isEmpty { WatchHaptics.play(.success) }
    }

    private func handle(_ context: WatchCompanionContext) {
        store.applyCompanionContext(context)
        lastContextSyncDate = store.companionContext?.updatedAt
    }

    nonisolated private func receive(_ dictionary: [String: Any]) {
        if let ack = WatchWireCodec.decode(WatchSyncAck.self, from: dictionary, expectedKind: .workoutAck) {
            Task { @MainActor in self.handle(ack) }
        } else if let context = WatchWireCodec.decode(
            WatchCompanionContext.self, from: dictionary, expectedKind: .companionContext
        ) {
            Task { @MainActor in self.handle(context) }
        }
    }

    // MARK: Session state

    private func activate() {
        guard !isActivating else { return }
        isActivating = true
        WCSession.default.activate()
    }

    private func ensureActivated() -> Bool {
        guard isSupported else { return false }
        guard WCSession.default.activationState == .activated else {
            activate()
            return false
        }
        return true
    }

    private func refreshSessionState() {
        guard isSupported else { return }
        let session = WCSession.default
        activationState = session.activationState
        guard session.activationState == .activated else {
            isReachable = false
            isCompanionAppInstalled = false
            return
        }
        isReachable = session.isReachable
        isCompanionAppInstalled = session.isCompanionAppInstalled
    }

    private func sessionChanged() {
        refreshSessionState()
        pushAllPendingWorkouts()
        if isReachable { requestCompanionContext() }
    }

    nonisolated private static func workoutID(in dictionary: [String: Any]) -> UUID? {
        WatchWireCodec.decode(WatchWorkoutPayload.self, from: dictionary, expectedKind: .workoutPush)?.id
    }
}

// MARK: - WCSessionDelegate

extension WatchSessionClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        // Picks up context delivered while the app wasn't running.
        receive(session.receivedApplicationContext)
        let activated = activationState == .activated
        Task { @MainActor in
            self.isActivating = false
            if activated {
                self.sessionChanged()
            } else {
                self.refreshSessionState()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshSessionState()
            if self.isReachable { self.sessionChanged() }
        }
    }

    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        Task { @MainActor in self.sessionChanged() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receive(applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message)
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        receive(message)
        replyHandler([:])
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        receive(userInfo)
    }

    nonisolated func session(
        _ session: WCSession,
        didFinish userInfoTransfer: WCSessionUserInfoTransfer,
        error: Error?
    ) {
        // Success only means delivered; the workout stays pending until iPhone's acknowledgment arrives.
        guard let error, let id = Self.workoutID(in: userInfoTransfer.userInfo) else { return }
        let message = error.localizedDescription
        Task { @MainActor in
            guard self.inFlight[id] == nil else { return }
            self.store.markPending(workoutID: id, error: message)
        }
    }
}
