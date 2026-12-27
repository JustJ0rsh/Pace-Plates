import Foundation
import SwiftData
import SQLite3

/// Recovery opens verified local copies. Originals and old recovery journals
/// remain available, and copied CloudKit metadata is never used for uploads.
@MainActor
enum RetainedHistoryRecovery {
    struct Candidate: Identifiable, Sendable {
        let url: URL
        let title: String
        let fullSchema: Bool
        let coachURL: URL?
        let summary: String
        let boundary: URL
        var continuedDirectory: UUID? = nil
        var usesOwnAssets = false
        var id: String { url.path }
    }

    struct Opened {
        let container: ModelContainer
        let notice: String
        var assetStoreURL: URL? = nil
    }

    private struct Selection: Codable {
        let version: Int
        let directory: UUID
        let fullSchema: Bool
        let historyIdentifier: String
        let coachIdentifier: String?
        let notice: String
        let continuedDirectory: UUID?
    }

    private static func folder(_ root: URL) -> URL {
        root.appendingPathComponent("RecoveredHistory", isDirectory: true)
    }

    private static func marker(_ root: URL) -> URL {
        folder(root).appendingPathComponent("selection.json")
    }

    private nonisolated static func requireRegular(_ url: URL, directory: Bool = false) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
        guard values.isSymbolicLink != true,
              (directory ? values.isDirectory == true : values.isRegularFile == true) else {
            throw CoachLocalOwnership.migrationError("A saved history location could not be read safely.")
        }
    }

    private static func requireOwned(_ url: URL, within root: URL) throws {
        let base = root.standardizedFileURL
        let file = url.standardizedFileURL
        guard file.pathComponents.starts(with: base.pathComponents), file != base else {
            throw CoachLocalOwnership.migrationError("A retained history location is outside its storage folder.")
        }
        try requireRegular(base, directory: true)
        var parent = file.deletingLastPathComponent()
        while parent.pathComponents != base.pathComponents {
            try requireRegular(parent, directory: true)
            parent.deleteLastPathComponent()
        }
        try requireRegular(file)
    }

    static func openSelected(root: URL) throws -> Opened? {
        guard FileManager.default.fileExists(atPath: marker(root).path) else { return nil }
        try requireOwned(marker(root), within: root)
        let selection = try JSONDecoder().decode(Selection.self, from: Data(contentsOf: marker(root)))
        guard [1, 2].contains(selection.version) else {
            throw CoachLocalOwnership.migrationError("The recovered history selection could not be read.")
        }
        let directory = folder(root).appendingPathComponent(selection.directory.uuidString, isDirectory: true)
        let history = directory.appendingPathComponent("default.store")
        try requireOwned(history, within: root)
        guard try CoachLocalOwnership.persistentStoreID(at: history) == selection.historyIdentifier else {
            throw CoachLocalOwnership.migrationError("The recovered history has a different storage identity.")
        }
        let coach = directory.appendingPathComponent("coach.store")
        if !selection.fullSchema {
            try requireOwned(coach, within: root)
            guard try CoachLocalOwnership.persistentStoreID(at: coach) == selection.coachIdentifier else {
                throw CoachLocalOwnership.migrationError("The recovered Coach history has a different storage identity.")
            }
        }
        return Opened(container: try open(history: history, coach: coach, fullSchema: selection.fullSchema),
                      notice: selection.notice, assetStoreURL: selection.version == 2 ? history : try continuedAssetStore(selection.continuedDirectory, root: root))
    }

    /// A separate history choice supersedes the failed recovery selection.
    /// Retain its bytes beside the original copies so it cannot block relaunch.
    static func retainSelectionForContinuation(root: URL) throws {
        guard FileManager.default.fileExists(atPath: marker(root).path) else { return }
        try requireOwned(marker(root), within: root)
        try FileManager.default.moveItem(at: marker(root),
            to: folder(root).appendingPathComponent("selection-superseded-\(UUID()).json"))
    }

    static func recoverAutomatically(legacy: URL, root: URL) async throws -> Opened? {
        let manager = FileManager.default
        // A previous recovery or explicit continuation can contain newer edits.
        // Damaged selections require review before choosing a different history.
        guard !manager.fileExists(atPath: marker(root).path),
              !manager.fileExists(atPath: root.appendingPathComponent("ContinuedHistory/selection.json").path) else { return nil }
        let localMarker = root.appendingPathComponent("selection.json")
        let restoration = restorationInfo(root)
        if manager.fileExists(atPath: localMarker.path), restoration.phase != "complete" {
            // With an unreadable split journal neither the old local snapshot
            // nor the cloud store proves which one has the latest changes.
            guard !restoration.exists || restoration.phase != nil,
                  let selected = selectedLocal(root) else { return nil }
            return try await recover(selected, root: root)
        }
        guard let current = candidate(legacy, title: "History on this device", fullSchema: false,
                                      coach: restoration.coach, within: legacy.deletingLastPathComponent(), coachRoot: root) else { return nil }
        return try await recover(current, root: root)
    }

    /// Older snapshots are choices for explicit review, never automatic
    /// replacements for a current store that may contain edits or deletions.
    static func candidates(legacy: URL, root: URL) -> [Candidate] {
        var result: [Candidate] = []
        let restoration = restorationInfo(root)
        if let current = candidate(legacy, title: "History on this device", fullSchema: false,
                                   coach: restoration.coach, within: legacy.deletingLastPathComponent(), coachRoot: root) { result.append(current) }
        if let selected = selectedLocal(root) { result.append(selected) }
        let manager = FileManager.default
        for directory in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard UUID(uuidString: directory.lastPathComponent) != nil else { continue }
            if let saved = candidate(directory.appendingPathComponent("default.store"), title: "Retained local copy",
                                     fullSchema: true, coach: nil, within: root) { result.append(saved) }
        }
        let restorationRoot = root.appendingPathComponent("iCloudRestoration", isDirectory: true)
        for directory in (try? manager.contentsOfDirectory(at: restorationRoot, includingPropertiesForKeys: nil)) ?? [] {
            guard UUID(uuidString: directory.lastPathComponent) != nil else { continue }
            let coach = directory.appendingPathComponent("coach/coach.store")
            for (relative, title, full, pairedCoach) in [
                ("full/default.store", "Saved before iCloud recovery", true, nil),
                ("history/default.store", "Prepared history copy", false, coach),
                ("retained-icloud/default.store", "Retained earlier history", false, nil)
            ] {
                if let saved = candidate(directory.appendingPathComponent(relative), title: title, fullSchema: full,
                                         coach: pairedCoach, within: root) { result.append(saved) }
            }
        }
        let recoveredRoot = folder(root)
        for directory in (try? manager.contentsOfDirectory(at: recoveredRoot, includingPropertiesForKeys: nil)) ?? [] {
            let provenance = directory.appendingPathComponent("selection.json")
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  (try? requireOwned(provenance, within: root)) != nil,
                  let data = try? Data(contentsOf: provenance),
                  let selection = try? JSONDecoder().decode(Selection.self, from: data),
                  [1, 2].contains(selection.version), selection.directory == id else { continue }
            let coach = directory.appendingPathComponent("coach.store")
            if var saved = candidate(directory.appendingPathComponent("default.store"), title: "Previously recovered history",
                                     fullSchema: !manager.fileExists(atPath: coach.path), coach: coach, within: root) {
                saved.continuedDirectory = selection.continuedDirectory
                saved.usesOwnAssets = selection.version == 2
                result.append(saved)
            }
        }
        let continuedRoot = root.appendingPathComponent("ContinuedHistory")
        for directory in (try? manager.contentsOfDirectory(at: continuedRoot, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  var saved = candidate(directory.appendingPathComponent("default.store"), title: "Separate history saved after an earlier issue",
                                        fullSchema: true, coach: nil, within: root) else { continue }
            saved.continuedDirectory = id
            result.append(saved)
        }
        var seen: Set<String> = []
        return result.filter { seen.insert($0.id).inserted }
    }

    static func recover(_ candidate: Candidate, root: URL, reviewDirectory: URL? = nil) async throws -> Opened {
        if FileManager.default.fileExists(atPath: root.path) { try requireRegular(root, directory: true) }
        try requireOwned(candidate.url, within: candidate.boundary)
        let assetStoreURL = candidate.usesOwnAssets ? candidate.url : try continuedAssetStore(candidate.continuedDirectory, root: root)
        let lock = try CoachLocalOwnership.MigrationLock(root: root)
        defer { withExtendedLifetime(lock) {} }
        try requireRegular(root, directory: true)
        if FileManager.default.fileExists(atPath: folder(root).path) { try requireRegular(folder(root), directory: true) }
        try CoachLocalOwnership.prepareDirectory(folder(root))
        try requireRegular(folder(root), directory: true)
        let id = UUID()
        let directory = reviewDirectory ?? folder(root).appendingPathComponent(id.uuidString, isDirectory: true)
        try CoachLocalOwnership.prepareDirectory(directory)
        var keepDirectory = false
        defer {
            if !keepDirectory { try? FileManager.default.removeItem(at: directory) }
        }
        let history = directory.appendingPathComponent("default.store")
        let coach = directory.appendingPathComponent("coach.store")
        let sourceHistory = candidate.url
        let historyCheckpoint = try await Task.detached(priority: .userInitiated) {
            try snapshot(sourceHistory, to: history)
        }.value
        // SwiftData's split files can retain the full model's empty tables.
        // Migrate only the disposable copies with that full model so no retained
        // table or column is removed before verification.
        let models = PersistenceController.legacyModelTypes + CoachPersistence.modelTypes
        try CloudSyncRestoration.prepareClosedLocalStore(at: history, modelTypes: models)
        let allowedTables = Set(models.map { "Z" + String(describing: $0).uppercased() })
        let allowedColumns = try CoachLocalOwnership.compiledMigrationColumns(for: models)
        try await Task.detached(priority: .userInitiated) {
            try CoachLocalOwnership.verifyRetainedColumns(historyCheckpoint, at: history,
                allowedNewTables: allowedTables, allowedNewColumns: allowedColumns)
        }.value

        var coachCheckpoint: CoachLocalOwnership.RawCheckpoint?
        var coachSource: URL?
        var coachCopy: URL?
        if !candidate.fullSchema {
            if let source = candidate.coachURL {
                do {
                    try requireOwned(source, within: root)
                    let scratch = directory.appendingPathComponent("CoachPreparation", isDirectory: true)
                    try CoachLocalOwnership.prepareDirectory(scratch)
                    let copy = scratch.appendingPathComponent("coach.store")
                    let checkpoint = try await Task.detached(priority: .userInitiated) {
                        try snapshot(source, to: copy)
                    }.value
                    try CloudSyncRestoration.prepareClosedLocalStore(at: copy, modelTypes: models)
                    try await Task.detached(priority: .userInitiated) {
                        try CoachLocalOwnership.verifyRetainedColumns(checkpoint, at: copy,
                            allowedNewTables: allowedTables, allowedNewColumns: allowedColumns)
                    }.value
                    coachCheckpoint = checkpoint
                    coachSource = source
                    coachCopy = copy
                } catch {
                    // A damaged Coach file must not hide readable activity history.
                    // Its original and any unselected copies remain available.
                }
            }
            if let coachCopy {
                try await Task.detached(priority: .userInitiated) {
                    try CoachLocalOwnership.copyStore(from: coachCopy, to: coach)
                    try CoachLocalOwnership.copyAuxiliaryFiles(from: coachCopy, to: coach)
                }.value
            } else {
                try CloudSyncRestoration.prepareClosedLocalStore(at: coach, modelTypes: CoachPersistence.modelTypes)
            }
        }
        let coachScratch = directory.appendingPathComponent("CoachPreparation", isDirectory: true)
        if FileManager.default.fileExists(atPath: coachScratch.path) {
            try FileManager.default.removeItem(at: coachScratch)
        }
        let container = try open(history: history, coach: coach, fullSchema: candidate.fullSchema)
        if let coachCheckpoint {
            try await Task.detached(priority: .userInitiated) {
                try CoachLocalOwnership.verifyRetainedColumns(coachCheckpoint, at: coach,
                    allowedNewTables: allowedTables, allowedNewColumns: allowedColumns)
            }.value
        }
        try await Task.detached(priority: .userInitiated) {
            try CoachLocalOwnership.verifyRetainedColumns(historyCheckpoint, at: history,
                allowedNewTables: allowedTables, allowedNewColumns: allowedColumns)
        }.value
        _ = try CoachLocalOwnership.identityInventory(container.mainContext)
        _ = try CoachLocalOwnership.snapshotDigest(container.mainContext)
        let unchangedHistory = try await Task.detached(priority: .userInitiated) {
            try CoachLocalOwnership.rawCheckpoint(sourceHistory).identity == historyCheckpoint.identity
        }.value
        guard unchangedHistory else {
            throw CoachLocalOwnership.migrationError("Saved history changed while recovery was being checked. Retry recovery.")
        }
        if let coachSource, let coachCheckpoint {
            let unchangedCoach = try await Task.detached(priority: .userInitiated) {
                try CoachLocalOwnership.rawCheckpoint(coachSource).identity == coachCheckpoint.identity
            }.value
            guard unchangedCoach else {
                throw CoachLocalOwnership.migrationError("Coach history changed while recovery was being checked. Retry recovery.")
            }
        }
        let notice = candidate.fullSchema || coachCheckpoint != nil
            ? "Your saved history was recovered into a verified local copy. New entries are saved here. iCloud sync is paused for this recovered history. All original files were kept. Export a backup before combining histories."
            : "Your workout, run, weight, and plan history was recovered into a verified local copy. Some additional Coach history could not be opened. New entries are saved here with iCloud sync paused. All original files were kept."
        try Task.checkCancellation()
        if reviewDirectory != nil {
            keepDirectory = true // The import owns this scratch directory until export finishes.
            return Opened(container: container, notice: notice, assetStoreURL: assetStoreURL)
        }
        // Recovered edits and deletes must never touch a retained photo or run checkpoint.
        let sourceAssets = assetStoreURL?.deletingLastPathComponent()
        let sourceCoach = CoachPersistence.directory(for: sourceAssets)
        let sourceBase = sourceAssets ?? sourceCoach.deletingLastPathComponent()
        let destinationCoach = CoachPersistence.directory(for: directory)
        try await Task.detached(priority: .userInitiated) {
            if FileManager.default.fileExists(atPath: sourceCoach.path) { try requireRegular(sourceCoach, directory: true) }
            try CoachLocalOwnership.copyVerifiedDirectory(from: sourceCoach.appendingPathComponent("Photos", isDirectory: true),
                                                          to: destinationCoach.appendingPathComponent("Photos", isDirectory: true))
            try CoachLocalOwnership.copyVerifiedDirectory(from: sourceBase.appendingPathComponent("ActiveRun", isDirectory: true),
                                                          to: directory.appendingPathComponent("ActiveRun", isDirectory: true))
        }.value
        if let runID = UserDefaults.standard.string(forKey: RunTracker.recoveryIdentityKey(for: sourceAssets)) {
            UserDefaults.standard.set(runID, forKey: RunTracker.recoveryIdentityKey(for: directory))
        }
        let selection = Selection(version: 2, directory: id, fullSchema: candidate.fullSchema,
            historyIdentifier: try CoachLocalOwnership.persistentStoreID(at: history),
            coachIdentifier: candidate.fullSchema ? nil : try CoachLocalOwnership.persistentStoreID(at: coach), notice: notice,
            continuedDirectory: nil)
        let selectionData = try JSONEncoder().encode(selection)
        try selectionData.write(to: directory.appendingPathComponent("selection.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        if FileManager.default.fileExists(atPath: marker(root).path) {
            try requireOwned(marker(root), within: root)
            try FileManager.default.copyItem(at: marker(root),
                to: folder(root).appendingPathComponent("selection-retained-\(UUID()).json"))
        }
        try selectionData.write(to: marker(root), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        keepDirectory = true // The durable startup selection now references this directory.
        let handle = try FileHandle(forWritingTo: marker(root))
        defer { try? handle.close() }
        try handle.synchronize()
        return Opened(container: container, notice: notice, assetStoreURL: history)
    }

    private static func continuedAssetStore(_ id: UUID?, root: URL) throws -> URL? {
        guard let id else { return nil }
        let store = root.appendingPathComponent("ContinuedHistory/\(id.uuidString)/default.store")
        try requireOwned(store, within: root)
        return store
    }

    private nonisolated static func snapshot(_ source: URL, to destination: URL) throws -> CoachLocalOwnership.RawCheckpoint {
        try requireRegular(source)
        let before = try CoachLocalOwnership.rawCheckpoint(source)
        try CoachLocalOwnership.copyStore(from: source, to: destination)
        try CoachLocalOwnership.copyAuxiliaryFiles(from: source, to: destination)
        guard try CoachLocalOwnership.rawCheckpoint(destination).identity == before.identity,
              try CoachLocalOwnership.rawCheckpoint(source).identity == before.identity else {
            throw CoachLocalOwnership.migrationError("Saved history changed while it was copied. Retry recovery.")
        }
        return before
    }

    private static func open(history: URL, coach: URL, fullSchema: Bool) throws -> ModelContainer {
        if fullSchema {
            let schema = PersistenceController.coachSchema
            return try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.recoveredConfigurationName,
                schema: schema, url: history, cloudKitDatabase: .none)])
        }
        return try CloudSyncRestoration.makeContainer(legacyURL: history, coachURL: coach, cloudKitMode: .none)
    }

    private static func selectedLocal(_ root: URL) -> Candidate? {
        let url = root.appendingPathComponent("selection.json")
        guard (try? requireOwned(url, within: root)) != nil,
              let data = try? Data(contentsOf: url),
              let selection = try? JSONDecoder().decode(CoachLocalOwnership.Selection.self, from: data),
              [1, 2].contains(selection.version), UUID(uuidString: selection.directory) != nil else { return nil }
        return candidate(root.appendingPathComponent(selection.directory).appendingPathComponent("default.store"),
                         title: "Selected history from version 2.5", fullSchema: true, coach: nil, within: root)
    }

    private static func restorationInfo(_ root: URL) -> (exists: Bool, phase: String?, coach: URL) {
        let folder = root.appendingPathComponent("iCloudRestoration", isDirectory: true)
        let url = folder.appendingPathComponent("restoration.json")
        let exists = FileManager.default.fileExists(atPath: url.path)
        if (try? requireOwned(url, within: root)) != nil,
           let data = try? Data(contentsOf: url),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["version"] as? Int == 2,
           let directory = object["directory"] as? String, UUID(uuidString: directory) != nil,
           let phase = object["phase"] as? String, ["prepared", "backingUp", "installing", "complete"].contains(phase) {
            return (exists, phase, folder.appendingPathComponent(directory).appendingPathComponent("coach/coach.store"))
        }
        return (exists, nil, folder.appendingPathComponent("coach.store"))
    }

    private static func candidate(_ url: URL, title: String, fullSchema: Bool, coach: URL?, within root: URL, coachRoot: URL? = nil) -> Candidate? {
        guard (try? requireOwned(url, within: root)) != nil,
              (try? CoachLocalOwnership.persistentStoreID(at: url)) != nil else { return nil }
        func count(_ table: String, in database: OpaquePointer) -> Int64? {
            var query: OpaquePointer?
            defer { sqlite3_finalize(query) }
            guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM \(table)", -1, &query, nil) == SQLITE_OK,
                  sqlite3_step(query) == SQLITE_ROW else { return nil }
            return sqlite3_column_int64(query, 0)
        }
        func coachCount(_ database: OpaquePointer) -> Int64 {
            CoachPersistence.modelTypes.reduce(Int64(0)) {
                $0 + (count("Z" + String(describing: $1).uppercased(), in: database) ?? 0)
            }
        }
        var parts: [String] = (try? CoachLocalOwnership.withReadableSource(url) { database in
            var labels: [String] = []
            for (table, label) in [("ZWORKOUTSESSION", "workouts"), ("ZRUNNINGSESSION", "runs"), ("ZWEIGHTENTRY", "weigh-ins")] {
                if let total = count(table, in: database) { labels.append("\(total) \(label)") }
            }
            if fullSchema {
                let total = coachCount(database)
                if total > 0 { labels.append("\(total) Coach records") }
            }
            return labels
        }) ?? []
        if !fullSchema, let coach, (try? requireOwned(coach, within: coachRoot ?? root)) != nil,
           let total = try? CoachLocalOwnership.withReadableSource(coach, coachCount), total > 0 {
            parts.append("\(total) Coach records")
        }
        return Candidate(url: url, title: title, fullSchema: fullSchema, coachURL: coach,
                         summary: parts.isEmpty ? "Saved history copy" : parts.joined(separator: " · "), boundary: root)
    }
}
