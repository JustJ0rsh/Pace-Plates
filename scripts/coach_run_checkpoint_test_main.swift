import CoreLocation
import Foundation
import SwiftData

// Stand-ins for the parts of the app a checkpoint does not depend on.
struct AppLaunchConfiguration {
    static let current = AppLaunchConfiguration()
    let isUITest = false, shouldSkipAutomationSideEffects = false
}
enum LocalHistoryContinuation {
    static let activeDirectory: URL? = FileManager.default.temporaryDirectory.appendingPathComponent("CoachRunChecks-\(UUID())", isDirectory: true)
    static let runRecoveryStore: RunRecoveryStore? = RunRecoveryStore(url: recoveryFile)
    static let recoveryFile = activeDirectory!.appendingPathComponent("ActiveRun/recovery.json")
}
enum WearableWorkoutInboxService {
    static let localDataPurgeCutoffDate: Date? = nil
    static let localDataPurgeGeneration = 0
    static func isCurrentLocalDataPurgeGeneration(_ generation: Int) -> Bool { true }
    static func isCurrentLocalDataPurgeGeneration(_ generation: Int, context: ModelContext) -> Bool { true }
}
@MainActor enum StreakService { static func refreshAndReport(using context: ModelContext) {} }
@MainActor enum CoachProgressionEvaluator { static func invalidateChangedEvidence(context: ModelContext) throws {} }
@MainActor final class RunAssistantService {
    static let shared = RunAssistantService()
    func completeScheduledSession(_ id: UUID, with run: RunningSession, context: ModelContext) -> Bool { false }
}
enum ElevationCalculator {
    static func calculateElevationMetrics(altitudes: [Double]) -> (ascent: Double, descent: Double, min: Double, max: Double)? { nil }
}
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    let isActive = false
    func start(startDate: Date, distanceMeters: Double = 0, paceSecondsPerUnit: Double? = nil, distanceUnit: String, activityType: String) {}
    func update(startDate: Date, duration: TimeInterval, distanceMeters: Double, paceSecondsPerUnit: Double?, distanceUnit: String, isPaused: Bool = false, resumeActivityType: String? = nil) {}
    func end() {}
}
@MainActor final class UIApplication {
    static let shared = UIApplication()
    var isProtectedDataAvailable = true
}
@MainActor final class PersistenceController {
    static let shared = PersistenceController()
    nonisolated static var legacyModelTypes: [any PersistentModel.Type] { legacyModels }
    let container = try! ModelContainer(for: Schema(legacyModels + CoachPersistence.modelTypes),
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
}

@main @MainActor
struct CoachRunCheckpointChecks {
    static var checks = 0
    static let context = PersistenceController.shared.container.mainContext
    static let file = LocalHistoryContinuation.recoveryFile
    static let previous = file.deletingLastPathComponent().appendingPathComponent("previous.json")
    static let store = LocalHistoryContinuation.runRecoveryStore!

    static func expect(_ condition: Bool, _ message: String) {
        checks += 1
        guard condition else { print("FAIL: \(message)"); cleanUp(); exit(1) }
    }
    static func cleanUp() {
        folder(writable: true)
        try? FileManager.default.removeItem(at: LocalHistoryContinuation.activeDirectory!)
        UserDefaults.standard.removeObject(forKey: RunTracker.recoveryIdentityKey(for: LocalHistoryContinuation.activeDirectory))
    }
    /// A read-only folder keeps the last file but fails every new write, like a full disk.
    static func folder(writable: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: file.deletingLastPathComponent().path)
    }
    /// Fails every write but still allows renames, which is what a full disk does.
    static func diskFull(_ full: Bool) {
        signal(SIGXFSZ, SIG_IGN)
        var limit = rlimit(); getrlimit(RLIMIT_FSIZE, &limit)
        limit.rlim_cur = full ? 0 : limit.rlim_max
        setrlimit(RLIMIT_FSIZE, &limit)
    }
    /// Waits for queued file writes, then for the database saves they may ask for.
    static func settle() async {
        for _ in 0..<2 {
            _ = await store.load()
            for _ in 0..<5 { await Task.yield() }
        }
    }
    static func databaseCopy() -> RunRecoverySnapshot? { try! CoachExecutionCoordinator.backedUpRunCheckpoint(context: context) }

    static func plannedRun() throws -> RunTracker {
        for old in try context.fetch(FetchDescriptor<CoachSessionExecution>()) { context.delete(old) }
        let template = CoachSessionTemplate.running(.init(kind: "running", id: "run", title: "Intervals", main: [
            .segment(.init(id: "first", activity: .run, target: .duration(seconds: 1_000))),
            .segment(.init(id: "second", activity: .run, target: .duration(seconds: 36_000)))]))
        let session = PlannedSession(plan: nil, title: "Intervals", activityType: "run", scheduledDate: Date(), weekIndex: 0, dayIndex: 0)
        session.prescriptionData = try JSONEncoder().encode(template)
        let execution = CoachSessionExecution()
        execution.plannedSessionID = session.id
        execution.prescriptionRevisionID = UUID()
        execution.prescriptionData = session.prescriptionData
        context.insert(session); context.insert(execution); try context.save()
        let tracker = RunTracker()
        tracker.plannedTarget = try CoachExecutionCoordinator.runTarget(session, execution: execution)
        tracker.startRun()
        return tracker
    }
    static func near(_ duration: Double?, _ second: Int) -> Bool { duration.map { abs($0 - Double(second)) < 1 } ?? false }
    /// One second of running at 3 m/s, exactly what the tracker's timer does.
    static func tick(_ tracker: RunTracker, _ second: Int) async {
        let now = tracker.startDate!.addingTimeInterval(Double(second) + 0.5)
        tracker.duration = Double(second)
        tracker.distance = Double(second) * 3
        tracker.route.append(CLLocation(coordinate: .init(latitude: 37 + Double(second) * 0.000027, longitude: -122), altitude: 0,
                                        horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: now))
        tracker.updateIntervals()
        tracker.checkpointRun(now: now)
        if second % 15 == 0 { await settle() }
    }
    static func relaunch() async -> RunTracker {
        let tracker = RunTracker()
        _ = await tracker.restoreInterruptedRun(context: context)
        return tracker
    }

    static func main() async throws {
        // An hour of running: the file every 15 seconds, the database only when needed.
        var tracker = try plannedRun()
        await settle()
        expect(databaseCopy()?.duration ?? -1 >= 0, "starting a run saves a database copy")
        var saves = 0, last = databaseCopy()?.revision, largestGap = 0.0, intervalSeenAt = 0
        for second in 1...3_600 {
            await tick(tracker, second)
            guard second % 15 == 0 else { continue }
            guard let copy = databaseCopy(), let saved = await store.load() else { expect(false, "both copies are readable at \(second) seconds"); return }
            if copy.revision != last { saves += 1; last = copy.revision }
            if intervalSeenAt == 0, copy.intervalState?.results.count == 1 { intervalSeenAt = second }
            largestGap = max(largestGap, Double(second) - copy.duration)
            expect(near(saved.duration, second), "the recovery file stays at the 15 second pace")
        }
        expect(saves <= 14, "the 15 second database save is back: \(saves) saves in an hour")
        expect(largestGap <= RunDatabaseCopySchedule.longestGap, "the database copy fell \(largestGap) seconds behind")
        expect((1_000...1_020).contains(intervalSeenAt), "an interval that finishes by itself reaches the database at the next checkpoint")

        // Backup, pause, edit while paused, resume and leaving the app all save at once.
        try tracker.checkpointForBackup(context: context)
        expect(databaseCopy()?.distanceMeters == 10_800, "a backup holds the run as it is now")
        for (name, action) in [("pause", { tracker.pauseRun() }), ("resume", { tracker.resumeRun() }),
                               ("interval change", { tracker.advanceInterval(skip: true) }),
                               ("leaving the app", { tracker.checkpointRun(force: true) })] as [(String, () -> Void)] {
            let before = databaseCopy()!.revision!
            action(); await settle()
            expect(databaseCopy()!.revision! > before, "\(name) saves a database copy at once")
        }
        tracker.pauseRun(); await settle()
        let older = databaseCopy()!
        tracker.intervalState?.results[0].effort = 7
        tracker.intervalState?.results[0].effortScale = "rpe"
        tracker.checkpointRun(force: true); await settle()
        try CoachExecutionCoordinator.mirrorRunCheckpoint(older, context: context)
        expect(databaseCopy()?.intervalState?.results.first?.effort == 7, "a late older checkpoint cannot undo an edit made while paused")
        tracker.clearCurrentRun(); await settle()

        // Failed file writes bring the 15 second database save back, and recovery uses it.
        tracker = try plannedRun()
        for second in 1...60 { await tick(tracker, second) }
        folder(writable: false)
        for second in 61...120 {
            await tick(tracker, second)
            if second % 15 == 0 { expect(near(databaseCopy()?.duration, second), "a failed file write must update the database at once") }
        }
        let staleFile = await store.load()
        expect(near(staleFile?.duration, 60), "the old file is still there")
        var recovered = await relaunch()
        expect(near(recovered.duration, 120) && recovered.distance == 360 && recovered.route.count == databaseCopy()?.points.count,
               "recovery prefers a newer database copy to an old file")
        folder(writable: true)
        for second in 121...180 { await tick(tracker, second) }
        let current = await store.load()
        expect(near(current?.duration, 180) && near(databaseCopy()?.duration, 120), "working file writes end the fallback")

        // While the phone is locked the file is unreadable, so recovery waits for it.
        UIApplication.shared.isProtectedDataAvailable = false
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let waiting = Task { await relaunch() }
        try await Task.sleep(for: .milliseconds(100))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        UIApplication.shared.isProtectedDataAvailable = true
        recovered = await waiting.value
        expect(near(recovered.duration, 180), "a locked relaunch waits for the newer file")

        expect([file, previous].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "each save keeps the checkpoint before it")

        // Losing or damaging one file at any moment costs at most one more checkpoint.
        let damage: [(String, (URL) throws -> Void)] = [
            ("missing", { try FileManager.default.removeItem(at: $0) }),
            ("empty", { try Data().write(to: $0) }),
            ("truncated", { try Data(contentsOf: $0).dropLast(40).write(to: $0) }),
            ("damaged", { var bytes = try Data(contentsOf: $0); bytes[bytes.count / 2] = 0; try bytes.write(to: $0) })]
        var second = 180
        for (name, harm) in damage {
            for (target, delay) in [(file, 7), (previous, 14), (file, 14)] {
                for _ in 0..<(30 + delay) { second += 1; await tick(tracker, second) }
                let saved = second - delay, kept = target == file ? saved - 15 : saved
                let good = try [file, previous].map { try Data(contentsOf: $0) }
                try harm(target)
                recovered = await relaunch()
                expect(near(recovered.duration, kept) && recovered.distance == Double(kept) * 3,
                       "a \(name) \(target.lastPathComponent) must recover \(kept) seconds, not \(recovered.duration)")
                try good[0].write(to: file); try good[1].write(to: previous)
                while second % 15 != 0 { second += 1; await tick(tracker, second) }
            }
        }
        // Killed after the rename and before the new file is written.
        try FileManager.default.removeItem(at: previous)
        try FileManager.default.moveItem(at: file, to: previous)
        recovered = await relaunch()
        expect(near(recovered.duration, second), "a kill between the two steps keeps the last checkpoint")
        // A full disk after a good save: the last file is kept and the database takes over.
        for _ in 1...30 { second += 1; await tick(tracker, second) }
        let lastGood = second
        diskFull(true)
        for _ in 1...45 { second += 1; await tick(tracker, second) }
        diskFull(false)
        let kept = await store.load()
        expect(near(kept?.duration, lastGood) && near(databaseCopy()?.duration, second), "a full disk keeps the last file and updates the database")
        recovered = await relaunch()
        expect(near(recovered.duration, second), "recovery after a full disk uses the newer database copy")
        let folderValues = try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        expect(folderValues.isExcludedFromBackup == true, "both files stay out of the phone's backup")

        // With both files bad, or only another run's file, the database copy is used.
        let copySecond = second
        for _ in 1...30 { second += 1; await tick(tracker, second) }
        try Data("damaged".utf8).write(to: file); try Data().write(to: previous)
        recovered = await relaunch()
        expect(near(recovered.duration, copySecond), "two damaged files fall back to the database")
        try FileManager.default.removeItem(at: file); try FileManager.default.removeItem(at: previous)
        recovered = await relaunch()
        expect(near(recovered.duration, copySecond), "two missing files fall back to the database")
        let copy = databaseCopy()!
        store.save(RunRecoverySnapshot(sessionID: UUID(), startDate: copy.startDate, duration: 900, distanceMeters: 1, distanceUnit: "mi",
            activityType: "running", plannedTarget: nil, points: [], recordedAt: Date().addingTimeInterval(9_000)))
        recovered = await relaunch()
        expect(near(recovered.duration, copySecond), "another run's file cannot hide this run's database copy")

        // The shipped app writes no number and one file. Both versions read each other's file.
        var released = try JSONSerialization.jsonObject(with: JSONEncoder().encode(copy)) as! [String: Any]
        released["revision"] = nil; released["duration"] = 4_000.0
        released["recordedAt"] = copy.recordedAt!.addingTimeInterval(60).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: released).write(to: file)
        recovered = await relaunch()
        expect(near(recovered.duration, 4_000), "a file from the shipped app is recovered")

        // Ending a run removes both files, and neither can bring it back.
        for _ in 1...30 { second += 1; await tick(tracker, second) }
        let oldFile = try Data(contentsOf: file)
        tracker.clearCurrentRun(); await settle()
        expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).isEmpty, "ending a run removes both files")
        try oldFile.write(to: previous) // what a kill during removal, or an older app version, can leave
        for execution in try context.fetch(FetchDescriptor<CoachSessionExecution>()) { context.delete(execution) }
        try context.save()
        recovered = await relaunch(); await settle()
        expect(recovered.startDate == nil && !FileManager.default.fileExists(atPath: previous.path), "an ended run cannot come back from the previous file")
        tracker = try plannedRun(); await settle()
        expect(!FileManager.default.fileExists(atPath: previous.path), "a new run starts without the last run's file")
        let started = tracker.startDate
        try FileManager.default.removeItem(at: file); try oldFile.write(to: previous)
        recovered = await relaunch()
        expect(recovered.startDate == started, "only the new run is recovered right after another run")

        // An ordinary run never touches the database.
        tracker.clearCurrentRun(); await settle()
        let untouched = databaseCopy()?.revision
        let ordinary = RunTracker()
        ordinary.startRun()
        for second in 1...30 { await tick(ordinary, second) }
        let plain = await store.load()
        expect(near(plain?.duration, 30) && databaseCopy()?.revision == untouched, "an ordinary run only uses the file")
        try FileManager.default.removeItem(at: file)
        recovered = await relaunch()
        expect(near(recovered.duration, 15), "an ordinary run also survives losing its newest file")
        ordinary.clearCurrentRun(); await settle()
        cleanUp()
        print("Coach run checkpoints: \(checks) checks passed; \(saves) database saves in one hour")
        exit(0)
    }
}
