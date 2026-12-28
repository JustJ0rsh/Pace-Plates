import Foundation
import os

struct RunRecoverySnapshot: Codable, Sendable {
    struct Point: Codable, Sendable {
        let latitude: Double
        let longitude: Double
        let altitude: Double
        let timestamp: Date
    }

    let sessionID: UUID
    let startDate: Date
    let duration: TimeInterval
    let distanceMeters: Double
    let distanceUnit: String
    let activityType: String
    let plannedTarget: ScheduledRunTarget?
    let points: [Point]
    var intervalState: CoachRunIntervalState? = nil
    var recordedAt: Date? = nil
    var completedPauses: [DateInterval]? = nil
    // Counts up within one run, so a clock change or an edit while paused keeps its order.
    var revision: Int? = nil

    func isNewer(than other: Self) -> Bool {
        if sessionID == other.sessionID, let revision, let otherRevision = other.revision { return revision > otherRevision }
        return (recordedAt ?? startDate) > (other.recordedAt ?? other.startDate)
    }

    /// The file is normally the newest. The database copy wins when there is no
    /// usable file, or when it is ahead because later file writes failed.
    static func latest(file: Self?, database: Self?, activeSessionID: String?) -> Self? {
        guard let file else { return database }
        guard let database, database.sessionID.uuidString == activeSessionID else { return file }
        return file.sessionID != database.sessionID || database.isNewer(than: file) ? database : file
    }

    var isValid: Bool {
        (intervalState?.isValid ?? true)
        && (plannedTarget?.canonicalOccurrenceID == nil || (plannedTarget?.executionID != nil
            && intervalState != nil && intervalState?.steps == plannedTarget?.structuredSteps
            && intervalState?.prescriptionRevisionID == plannedTarget?.prescriptionRevisionID))
        && (plannedTarget?.structuredSteps.map { CoachRunIntervalState(steps: $0, prescriptionRevisionID: plannedTarget?.prescriptionRevisionID).isValid } ?? true)
        && duration.isFinite && duration >= 0 && distanceMeters.isFinite && distanceMeters >= 0 &&
        startDate.timeIntervalSince1970.isFinite && ["mi", "km"].contains(distanceUnit) &&
        (recordedAt.map { $0.timeIntervalSince1970.isFinite } ?? true) &&
        (completedPauses?.allSatisfy { $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite && $0.end >= $0.start } ?? true) &&
        points.count <= 1_400 && points.allSatisfy {
            $0.latitude.isFinite && (-90...90).contains($0.latitude) &&
            $0.longitude.isFinite && (-180...180).contains($0.longitude) &&
            $0.altitude.isFinite && $0.timestamp.timeIntervalSince1970.isFinite
        }
    }
}

/// Every database save reloads the visited tabs, so a run saves there only when
/// something changed. The recovery file covers the time in between.
struct RunDatabaseCopySchedule {
    static let longestGap: TimeInterval = 300
    private var savedAt: Date?
    private var savedIntervals = 0

    func isDue(force: Bool, intervals: Int, now: Date) -> Bool {
        force || intervals != savedIntervals || savedAt.map { abs(now.timeIntervalSince($0)) >= Self.longestGap } != false
    }

    mutating func saved(intervals: Int, now: Date) {
        savedAt = now
        savedIntervals = intervals
    }
}

/// Serial disk operations preserve save/discard ordering without doing JSON or
/// file I/O on the UI thread. These local recovery files are excluded from backup.
final class RunRecoveryStore: @unchecked Sendable {
    static let shared = RunRecoveryStore()
    private let queue = DispatchQueue(label: "pace.run-recovery", qos: .utility)
    private let logger = Logger(subsystem: "Jorsh.WorkingOut", category: "run-recovery")
    private let url: URL
    // The last checkpoint before the current one, in case that file is lost or damaged.
    private var previousURL: URL { url.deletingLastPathComponent().appendingPathComponent("previous.json") }

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ActiveRun/recovery.json")
    }

    func save(_ snapshot: RunRecoverySnapshot, onFailure: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            do {
                guard snapshot.isValid else { return }
                let directory = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var directoryURL = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directoryURL.setResourceValues(values)
                let data = try JSONEncoder().encode(snapshot)
                // A rename keeps the old file without writing it again. The first save has none.
                _ = rename(url.path, previousURL.path)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            } catch {
                logger.error("Could not checkpoint active run: \(error.localizedDescription, privacy: .public)")
                onFailure?()
            }
        }
    }

    func load() async -> RunRecoverySnapshot? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: read(url) ?? read(previousURL)) }
        }
    }

    private func read(_ url: URL) -> RunRecoverySnapshot? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1_024 * 1_024,
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(RunRecoverySnapshot.self, from: data),
              snapshot.isValid else { return nil }
        return snapshot
    }

    func clear() {
        queue.async { [self] in
            for file in [previousURL, url] where FileManager.default.fileExists(atPath: file.path) {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    logger.error("Could not remove active run checkpoint: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
}
