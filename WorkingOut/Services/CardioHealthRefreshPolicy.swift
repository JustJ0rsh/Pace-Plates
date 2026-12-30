import Foundation
import os

/// Rotate bounded Health queries through the entire saved history, including
/// records whose source never supplies optional metrics.
enum CardioHealthRefreshPolicy {
    nonisolated static func isDue(lastAttempt: Date?, now: Date, interval: TimeInterval) -> Bool {
        guard let lastAttempt else { return true }
        // A clock correction must not strand a future-dated attempt.
        return lastAttempt > now || now.timeIntervalSince(lastAttempt) >= interval
    }

    struct Candidate {
        let id: UUID
        let date: Date
        let lastAttempt: Date?
    }

    nonisolated static func batchIDs(_ candidates: [Candidate], limit: Int) -> Set<UUID> {
        Set(candidates.sorted {
            let firstAttempt = $0.lastAttempt ?? .distantPast
            let secondAttempt = $1.lastAttempt ?? .distantPast
            if firstAttempt != secondAttempt { return firstAttempt < secondAttempt }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.id.uuidString < $1.id.uuidString
        }.prefix(max(0, limit)).map(\.id))
    }
}

/// When this device last asked Apple Health about each record. Every device reads its own
/// Health store, so this stays out of the iCloud-synced rows: stamping a run there uploads it
/// again, route included, even when Health had no news.
struct CardioHealthAttempts: Codable, Equatable {
    var runDistances: [UUID: Date] = [:]
    var itemDistances: [UUID: Date] = [:]
    var itemDetails: [UUID: Date] = [:]

    mutating func keepOnly(runs: Set<UUID>, items: Set<UUID>) {
        runDistances = runDistances.filter { runs.contains($0.key) }
        itemDistances = itemDistances.filter { items.contains($0.key) }
        itemDetails = itemDetails.filter { items.contains($0.key) }
    }
}

/// A missing or unreadable file is safe: each record falls back to the date stored on its row,
/// and the refresh stays limited to one batch per sync.
@MainActor
final class CardioHealthAttemptStore {
    static let shared = CardioHealthAttemptStore(
        url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CardioHealth/attempts.plist")
    )

    private let url: URL?
    /// Kept in memory so the batches still rotate this launch if the file cannot be written.
    private(set) lazy var attempts: CardioHealthAttempts = {
        guard let url, let data = try? Data(contentsOf: url) else { return .init() }
        return (try? PropertyListDecoder().decode(CardioHealthAttempts.self, from: data)) ?? .init()
    }()

    /// Without a URL the attempts last only as long as this object.
    init(url: URL?) { self.url = url }

    /// Call only after the matching rows are saved. The other order could record an attempt
    /// whose Health values were lost, and hide them until the next day.
    func save(_ updated: CardioHealthAttempts) {
        guard updated != attempts else { return }
        attempts = updated
        guard let url else { return }
        do {
            var directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(updated).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Logger(subsystem: "Jorsh.WorkingOut", category: "cardio-inbox")
                .error("Could not save Health attempt times: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clear() {
        attempts = .init()
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
