import Foundation
import SwiftData
import WatchConnectivity
import os

extension Notification.Name {
    static let watchWorkoutDidImport = Notification.Name("WatchWorkoutDidImport")
}

@MainActor
@Observable
final class WatchConnectivityManager: NSObject {
    static let shared = WatchConnectivityManager()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Jorsh.WorkingOut",
        category: "watch-sync"
    )

    private(set) var isSupported: Bool = WCSession.isSupported()
    private(set) var activationState: WCSessionActivationState = .notActivated
    private(set) var isPaired: Bool = false
    private(set) var isWatchAppInstalled: Bool = false
    private(set) var isReachable: Bool = false
    private(set) var pendingImportCount: Int = 0
    private(set) var lastSyncedWorkoutTitle: String?
    private(set) var lastSyncedAt: Date?
    private(set) var lastContextPushAt: Date?
    private(set) var lastSyncError: String?
    private(set) var recentImportedBannerMessage: String?

    private var hasActivated = false
    private var stagedWorkouts: [WatchWorkoutPayload] = []
    private var lastContextPushAttempt: Date?
    private let stagingURL: URL

    private var needsStagingReload = false

    init(stagingFile: URL? = nil) {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = baseDir.appendingPathComponent("PacePlatesWatchSync", isDirectory: true)
        self.stagingURL = stagingFile ?? folder.appendingPathComponent("WatchPendingImports.json")
        super.init()
        loadStagedWorkouts()
    }

    func activateIfNeeded() {
        guard !AppLaunchConfiguration.current.shouldSkipAutomationSideEffects else { return }
        guard WCSession.isSupported() else {
            isSupported = false
            return
        }
        isSupported = true
        guard !hasActivated else { return }
        hasActivated = true

        let session = WCSession.default
        session.delegate = self
        session.activate()
        refreshSessionFlags(from: session)
    }

    func dismissImportBanner() {
        recentImportedBannerMessage = nil
    }

    private struct SendableReplyBox: @unchecked Sendable {
        let reply: ([String: Any]) -> Void
    }

    @discardableResult
    func drainPendingImportsIfReady(sendWireAck: Bool = true) -> WatchSyncAck? {
        drainPendingImports(using: PersistenceController.shared, sendWireAck: sendWireAck)
    }

    func drainPendingImports(using persistence: PersistenceController, sendWireAck: Bool) -> WatchSyncAck? {
        if needsStagingReload { loadStagedWorkouts() }
        guard !stagedWorkouts.isEmpty else { return nil }
        guard persistence.isCoachLocal, !persistence.isPreparingStorage, persistence.storageError == nil else {
            Self.logger.info("Deferring Watch workout import while storage is unavailable or preparing (pending=\(self.stagedWorkouts.count))")
            return nil
        }

        let context = persistence.container.mainContext
        let fallbackUnit = UserDefaults.standard.string(forKey: "weightUnit") ?? "lbs"

        var acknowledgedIDs: [UUID] = []
        var importedCount = 0
        var duplicateCount = 0
        var lastImportedTitle: String?
        var remaining: [WatchWorkoutPayload] = []

        for workout in stagedWorkouts {
            do {
                let result = try WatchWorkoutImporter.importWorkout(
                    workout,
                    into: context,
                    fallbackUnit: fallbackUnit
                )
                switch result {
                case .imported(let id):
                    acknowledgedIDs.append(id)
                    importedCount += 1
                    lastImportedTitle = workout.sanitized(fallbackUnit: fallbackUnit).title
                case .duplicate(let id):
                    acknowledgedIDs.append(id)
                    duplicateCount += 1
                case .skippedEmpty:
                    // No record was committed, so the Watch must retain its copy.
                    lastSyncError = "An empty Watch workout could not be imported."
                }
            } catch {
                Self.logger.error("Failed to import Watch workout \(workout.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                lastSyncError = "Couldn’t save Watch workout right now. It remains queued safely."
                remaining.append(workout)
            }
        }

        stagedWorkouts = remaining
        pendingImportCount = remaining.count
        saveStagedWorkouts()

        guard !acknowledgedIDs.isEmpty else { return nil }

        let ack = WatchSyncAck(
            workoutIDs: acknowledgedIDs,
            receivedAt: Date(),
            importedCount: importedCount,
            duplicateCount: duplicateCount
        )

        if importedCount > 0 {
            lastSyncedAt = Date()
            lastSyncedWorkoutTitle = lastImportedTitle
            if remaining.isEmpty { lastSyncError = nil }
            if importedCount == 1, let title = lastImportedTitle {
                recentImportedBannerMessage = "Synced “\(title)” from Apple Watch"
            } else {
                recentImportedBannerMessage = "Synced \(importedCount) workouts from Apple Watch"
            }
            NotificationCenter.default.post(name: .watchWorkoutDidImport, object: ack)
            pushCompanionContextIfReady(force: true)
        }

        if sendWireAck {
            sendAckToWatch(ack)
        }
        return ack
    }

    func pushCompanionContextIfReady(force: Bool = false) {
        guard !AppLaunchConfiguration.current.shouldSkipAutomationSideEffects else { return }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        refreshSessionFlags(from: session)
        guard session.activationState == .activated,
              session.isPaired,
              session.isWatchAppInstalled else { return }

        let persistence = PersistenceController.shared
        guard !persistence.isPreparingStorage, persistence.storageError == nil else { return }

        let now = Date()
        if !force, let lastAttempt = lastContextPushAttempt, now.timeIntervalSince(lastAttempt) < 10 {
            return
        }
        lastContextPushAttempt = now

        guard let encoded = buildEncodedCompanionContext() else { return }
        do {
            try session.updateApplicationContext(encoded)
            lastContextPushAt = now
            lastSyncError = nil
            Self.logger.info("Updated Watch applicationContext")
        } catch {
            Self.logger.error("Failed to update Watch applicationContext: \(error.localizedDescription, privacy: .public)")
            lastSyncError = error.localizedDescription
        }
    }

    private func buildEncodedCompanionContext() -> [String: Any]? {
        let persistence = PersistenceController.shared
        guard !persistence.isPreparingStorage, persistence.storageError == nil else { return nil }
        let unit = UserDefaults.standard.string(forKey: "weightUnit") ?? "lbs"
        let companionContext = WatchWorkoutImporter.buildCompanionContext(
            context: persistence.container.mainContext,
            preferredWeightUnit: unit
        )
        return try? WatchWireCodec.encode(companionContext, kind: .companionContext)
    }

    private func sendAckToWatch(_ ack: WatchSyncAck) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated,
              session.isPaired,
              session.isWatchAppInstalled else { return }
        guard let encoded = try? WatchWireCodec.encode(ack, kind: .workoutAck) else { return }
        if session.isReachable {
            session.sendMessage(encoded, replyHandler: nil) { @Sendable error in
                Task { @MainActor in
                    Self.logger.info("Ack sendMessage fell back to transferUserInfo: \(error.localizedDescription, privacy: .public)")
                    let session = WCSession.default
                    guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
                          let retry = try? WatchWireCodec.encode(ack, kind: .workoutAck) else { return }
                    session.transferUserInfo(retry)
                }
            }
        } else {
            session.transferUserInfo(encoded)
        }
    }

    private func refreshSessionFlags(from session: WCSession) {
        activationState = session.activationState
        guard session.activationState == .activated else {
            isPaired = false
            isWatchAppInstalled = false
            isReachable = false
            return
        }
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
        isReachable = session.isReachable
    }

    func enqueueStagedWorkout(_ payload: WatchWorkoutPayload) {
        if needsStagingReload { loadStagedWorkouts() }
        guard !needsStagingReload, !stagedWorkouts.contains(where: { $0.id == payload.id }) else { return }
        stagedWorkouts.append(payload)
        pendingImportCount = stagedWorkouts.count
        saveStagedWorkouts()
    }

    private func loadStagedWorkouts() {
        do {
            let data = try Data(contentsOf: stagingURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            stagedWorkouts = try decoder.decode([WatchWorkoutPayload].self, from: data)
            pendingImportCount = stagedWorkouts.count
            needsStagingReload = false
        } catch CocoaError.fileReadNoSuchFile {
            needsStagingReload = false
        } catch {
            // A background wake can precede first unlock. Never replace an unreadable queue.
            needsStagingReload = true
            lastSyncError = "Couldn’t open pending Watch workouts. Unlock your iPhone and retry."
            Self.logger.error("Failed reading staged Watch workouts: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func saveStagedWorkouts() {
        do {
            let folder = stagingURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(stagedWorkouts)
            try data.write(to: stagingURL, options: [.atomic])
        } catch {
            lastSyncError = "Couldn’t update the Watch queue. Keep unsynced workouts on your Watch and retry."
            Self.logger.error("Failed persisting staged Watch workouts: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func handleIncoming(
        kind: WatchWireMessageKind?,
        data: Data?,
        replyBox: SendableReplyBox?
    ) {
        guard let kind else {
            replyBox?.reply([:])
            return
        }

        switch kind {
        case .workoutPush:
            guard let data else {
                replyBox?.reply([:])
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            guard let workout = try? decoder.decode(WatchWorkoutPayload.self, from: data) else {
                replyBox?.reply([:])
                return
            }

            enqueueStagedWorkout(workout)
            if let ack = drainPendingImportsIfReady(sendWireAck: replyBox == nil),
               let replyDict = try? WatchWireCodec.encode(ack, kind: .workoutAck) {
                replyBox?.reply(replyDict)
            } else {
                // No receipt until SwiftData commits. The Watch will keep its copy and retry.
                replyBox?.reply([:])
            }

        case .requestContext:
            if let encoded = buildEncodedCompanionContext() {
                replyBox?.reply(encoded)
                pushCompanionContextIfReady(force: true)
            } else {
                replyBox?.reply([:])
            }

        case .workoutAck, .companionContext:
            replyBox?.reply([:])
        }
    }
}

extension WatchConnectivityManager: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let errorMessage = error?.localizedDescription
        Task { @MainActor in
            self.activationState = activationState
            self.isPaired = paired
            self.isWatchAppInstalled = installed
            self.isReachable = reachable
            if let errorMessage {
                self.hasActivated = false
                self.lastSyncError = errorMessage
            }
            if activationState == .activated {
                _ = self.drainPendingImportsIfReady()
                self.pushCompanionContextIfReady()
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let state = session.activationState
        Task { @MainActor in
            self.activationState = state
            self.isPaired = paired
            self.isWatchAppInstalled = installed
            self.isReachable = reachable
        }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let state = session.activationState
        Task { @MainActor in
            self.activationState = state
            self.isPaired = paired
            self.isWatchAppInstalled = installed
            self.isReachable = reachable
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let state = session.activationState
        Task { @MainActor in
            self.activationState = state
            self.isPaired = paired
            self.isWatchAppInstalled = installed
            self.isReachable = reachable
            if paired && installed {
                self.pushCompanionContextIfReady(force: true)
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let state = session.activationState
        Task { @MainActor in
            self.activationState = state
            self.isPaired = paired
            self.isWatchAppInstalled = installed
            self.isReachable = reachable
            if reachable {
                _ = self.drainPendingImportsIfReady()
                self.pushCompanionContextIfReady()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let kind = WatchWireCodec.messageKind(in: message)
        let data = message[WatchWireCodec.dataKey] as? Data
        Task { @MainActor in
            self.handleIncoming(kind: kind, data: data, replyBox: nil)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let kind = WatchWireCodec.messageKind(in: message)
        let data = message[WatchWireCodec.dataKey] as? Data
        let box = SendableReplyBox(reply: replyHandler)
        Task { @MainActor in
            self.handleIncoming(kind: kind, data: data, replyBox: box)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let kind = WatchWireCodec.messageKind(in: userInfo)
        let data = userInfo[WatchWireCodec.dataKey] as? Data
        Task { @MainActor in
            self.handleIncoming(kind: kind, data: data, replyBox: nil)
        }
    }
}
