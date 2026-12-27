#if DEBUG
import Foundation
import SwiftData
import UIKit

@MainActor
enum RetainedHistoryRecoveryRegressionChecks {
    // SwiftData can checkpoint a WAL after its autorelease pool drains. Keep the
    // seed writer alive during backup and give recovery only the closed copy.
    private static func snapshotFixture(_ source: URL, to destination: URL, writer: ModelContainer) throws {
        try withExtendedLifetime(writer) {
            try CoachLocalOwnership.copyStore(from: source, to: destination)
            try CoachLocalOwnership.copyAuxiliaryFiles(from: source, to: destination)
            let expected = try CoachLocalOwnership.rawCheckpoint(source).identity
            guard try CoachLocalOwnership.rawCheckpoint(destination).identity == expected else {
                throw CoachRepositoryError.invalidValue("retained history fixture lost records or external assets during backup")
            }
        }
    }

    static func seedLegacy(at url: URL) throws -> UUID {
        let id = UUID()
        try CoachLocalOwnership.prepareDirectory(url.deletingLastPathComponent())
        try autoreleasepool {
            let seed = url.deletingLastPathComponent().appendingPathComponent("fixture-history.store")
            let coach = url.deletingLastPathComponent().appendingPathComponent("fixture-coach.store")
            let container = try CloudSyncRestoration.makeContainer(legacyURL: seed, coachURL: coach, cloudKitMode: .none)
            container.mainContext.insert(WeightEntry(id: id, weight: 88, weightUnit: "kg"))
            let workout = WorkoutSession(title: "Recovered original workout")
            let log = ExerciseLog(reps: 8, weight: 60, weightUnit: "kg", setNumber: 1, exerciseName: "Recovered bench")
            log.workoutSession = workout
            container.mainContext.insert(workout)
            container.mainContext.insert(log)
            let run = RunningSession(distance: 5, distanceUnit: "km", duration: 1800,
                                     locations: Data(repeating: 17, count: 2_500_000))
            container.mainContext.insert(run)
            try container.mainContext.save()
            try snapshotFixture(seed, to: url, writer: container)
        }
        return id
    }

    static func run() async throws -> Int {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RetainedHistoryChecks-\(UUID())")
        try CoachLocalOwnership.prepareDirectory(folder)
        let originalAssetStore = LocalHistoryContinuation.activeDirectory?.appendingPathComponent("default.store")
        defer {
            LocalHistoryContinuation.activate(storeURL: originalAssetStore)
            try? FileManager.default.removeItem(at: folder)
        }
        var checks = 0
        func require(_ condition: Bool, _ message: String) throws {
            checks += 1
            guard condition else { throw CoachRepositoryError.invalidValue("retained history recovery: " + message) }
        }
        func paths(_ name: String) throws -> (URL, URL) {
            let directory = folder.appendingPathComponent(name)
            try CoachLocalOwnership.prepareDirectory(directory)
            return (directory.appendingPathComponent("default.store"), directory.appendingPathComponent("ownership"))
        }
        func brokenCoach(_ root: URL) throws -> URL {
            let directory = root.appendingPathComponent("iCloudRestoration")
            try CoachLocalOwnership.prepareDirectory(directory)
            let url = directory.appendingPathComponent("coach.store")
            try Data("synthetic unreadable Coach store".utf8).write(to: url)
            return url
        }
        func verifyOriginal(_ controller: PersistenceController, weight: UUID) throws {
            let context = controller.container.mainContext
            try require(controller.storageError == nil && controller.isUsingRecoveredHistory && !controller.isCloudBacked,
                        "readable history is recovered before an empty-history choice and stays local. \(controller.storageError ?? "No storage error")")
            try require(try context.fetch(FetchDescriptor<WeightEntry>()).contains { $0.id == weight && $0.weight == 88 && $0.weightUnit == "kg" },
                        "original weight identity, value and units are visible")
            let log = try context.fetch(FetchDescriptor<ExerciseLog>()).first
            try require(log?.reps == 8 && log?.weight == 60 && log?.workoutSession?.title == "Recovered original workout",
                        "workout sets retain their values and physical parent relationship")
            try require(try context.fetch(FetchDescriptor<RunningSession>()).first(where: { $0.distance == 5 })?.locations == Data(repeating: 17, count: 2_500_000),
                        "external route bytes survive recovery")
            try require(controller.container.configurations.allSatisfy { !$0.isStoredInMemoryOnly },
                        "recovered history has durable on-disk storage")
        }

        let previewLegacy = folder.appendingPathComponent("preview-history/default.store")
        let previewRoot = folder.appendingPathComponent("preview-coach")
        let previewCoach = previewRoot.appendingPathComponent("iCloudRestoration/coach.store")
        try CoachLocalOwnership.prepareDirectory(previewLegacy.deletingLastPathComponent())
        try CoachLocalOwnership.prepareDirectory(previewCoach.deletingLastPathComponent())
        try autoreleasepool {
            let preview = try CloudSyncRestoration.makeContainer(legacyURL: previewLegacy, coachURL: previewCoach, cloudKitMode: .none)
            preview.mainContext.insert(CoachNutritionLog())
            try preview.mainContext.save()
        }
        let previewCandidates = RetainedHistoryRecovery.candidates(legacy: previewLegacy, root: previewRoot)
        try require(previewCandidates.first(where: { $0.url == previewLegacy })?.summary.contains("1 Coach records") == true,
                    "preview includes Coach records from a separate app-group root")

        let (legacy, root) = try paths("unreadable-coach")
        let originalID = try seedLegacy(at: legacy)
        let corruptCoach = try brokenCoach(root)
        let before = try CoachLocalOwnership.rawCheckpoint(legacy).identity
        let corruptBytes = try Data(contentsOf: corruptCoach)
        let controller = PersistenceController(restoringCloudKit: .none, inMemory: false, legacyStore: legacy, ownershipRoot: root)
        await controller.prepareStorageIfNeeded()
        try verifyOriginal(controller, weight: originalID)
        try require(try CoachLocalOwnership.rawCheckpoint(legacy).identity == before && Data(contentsOf: corruptCoach) == corruptBytes,
                    "automatic recovery does not rewrite either retained original")
        try require(controller.cloudHistoryStatus.message.contains("Some additional Coach history"),
                    "partial Coach availability is explained while activity history opens")
        let addedID = UUID()
        controller.container.mainContext.insert(WeightEntry(id: addedID, weight: 77, weightUnit: "kg"))
        try controller.container.mainContext.save()
        let reopened = PersistenceController(restoringCloudKit: .none, inMemory: false, legacyStore: legacy, ownershipRoot: root)
        try verifyOriginal(reopened, weight: originalID)
        try require(try reopened.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).contains { $0.id == addedID },
                    "new recovered-history entries survive reopening without recopying stale originals")
        let backup = try await DataBackupService.exportAll(context: reopened.container.mainContext)
        defer { try? FileManager.default.removeItem(at: backup) }
        let imported = PersistenceController(inMemory: true, cloudKitMode: .none)
        try await DataBackupService.import(from: backup, context: imported.container.mainContext)
        try require(try imported.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).count == 2,
                    "recovered data remains portable through actual backup export and import")

        let recoveredMarker = root.appendingPathComponent("RecoveredHistory/selection.json")
        let markerBytes = try Data(contentsOf: recoveredMarker)
        try Data("unreadable recovery selection".utf8).write(to: recoveredMarker)
        let damagedSelection = PersistenceController(restoringCloudKit: .none, inMemory: false, legacyStore: legacy, ownershipRoot: root)
        await damagedSelection.prepareStorageIfNeeded()
        try require(damagedSelection.storageError != nil && !damagedSelection.isUsingRecoveredHistory,
                    "a damaged recovered selection cannot roll back new entries automatically")
        guard let retained = damagedSelection.retainedHistoryCandidates.first(where: { $0.title == "Previously recovered history" }) else {
            throw CoachRepositoryError.invalidValue("recovered copy was not offered for review")
        }
        await damagedSelection.recoverRetainedCopy(retained)
        try require(damagedSelection.storageError == nil,
                    "the user can recover a retained current copy despite damaged selection metadata")
        try require(try damagedSelection.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).contains { $0.id == addedID },
                    "reviewed recovery keeps edits that were absent from the old original")
        try require(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("RecoveredHistory").path).contains { $0.hasPrefix("selection-retained-") },
                    "the damaged selection is kept when a reviewed copy is selected")
        try require(markerBytes != Data(contentsOf: recoveredMarker), "reviewed selection identifies the newly verified copy")

        let (selectedLegacy, selectedRoot) = try paths("selected-with-missing-journal")
        let selectedID = try seedLegacy(at: selectedLegacy)
        let selected = try CoachLocalOwnership.newStagingStore(root: selectedRoot)
        let selectedSeed = selectedLegacy.deletingLastPathComponent().appendingPathComponent("fixture-selected.store")
        try CoachLocalOwnership.copyStore(from: selectedLegacy, to: selectedSeed)
        try CoachLocalOwnership.copyAuxiliaryFiles(from: selectedLegacy, to: selectedSeed)
        try CloudSyncRestoration.prepareClosedLocalStore(at: selectedSeed, modelTypes: PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        var duplicateID = UUID()
        try autoreleasepool {
            let schema = PersistenceController.coachSchema
            let local = try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.recoveredConfigurationName,
                schema: schema, url: selectedSeed, cloudKitDatabase: .none)])
            duplicateID = try local.mainContext.fetch(FetchDescriptor<RunningSession>()).first!.id
            local.mainContext.insert(RunningSession(id: duplicateID, distance: 6, distanceUnit: "km", duration: 1900,
                notes: "Distinct retained duplicate", locations: Data(repeating: 23, count: 4096)))
            try local.mainContext.save()
            try snapshotFixture(selectedSeed, to: selected, writer: local)
        }
        let missingJournal = CoachLocalOwnership.MigrationJournal(id: UUID(), source: selectedLegacy.path,
            directory: selected.deletingLastPathComponent().lastPathComponent, phase: "active", checkpoint: "retained")
        try CoachLocalOwnership.select(selected, legacy: selectedLegacy, root: selectedRoot, journal: missingJournal)
        let selectedBefore = try CoachLocalOwnership.rawCheckpoint(selected).identity
        let selectedController = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: selectedLegacy, ownershipRoot: selectedRoot)
        await selectedController.prepareStorageIfNeeded()
        try verifyOriginal(selectedController, weight: selectedID)
        try require(try CoachLocalOwnership.rawCheckpoint(selected).identity == selectedBefore,
                    "a missing old migration journal does not require starting history again")
        let duplicateRuns = try selectedController.container.mainContext.fetch(FetchDescriptor<RunningSession>()).filter { $0.id == duplicateID }
        let definition = ExerciseDefinition(name: "Recovery write check", muscleGroup: "Chest", isUserDefined: true)
        selectedController.container.mainContext.insert(definition)
        try selectedController.container.mainContext.save()
        try require(CoachPersistence.isLocal(selectedController.container.mainContext), "full recovered history supports local Coach writes")
        let selectedReopened = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: selectedLegacy, ownershipRoot: selectedRoot)
        try require(try selectedReopened.container.mainContext.fetch(FetchDescriptor<ExerciseDefinition>()).contains { $0.id == definition.id },
                    "full recovered history accepts new exercise definitions and retains them after reopening")
        try require(duplicateRuns.count == 2 && Set(duplicateRuns.map(\.persistentModelID)).count == 2
                    && Set(duplicateRuns.map(\.distance)) == [5, 6],
                    "distinct physical rows with one app UUID survive recovery independently")

        // A prepared split has two databases in the same restoration stage.
        let (stagedLegacy, stagedRoot) = try paths("prepared-split")
        let stage = stagedRoot.appendingPathComponent("iCloudRestoration/\(UUID().uuidString)")
        let history = stage.appendingPathComponent("history/default.store")
        let coach = stage.appendingPathComponent("coach/coach.store")
        try CoachLocalOwnership.prepareDirectory(history.deletingLastPathComponent())
        try CoachLocalOwnership.prepareDirectory(coach.deletingLastPathComponent())
        try autoreleasepool {
            // Check closed copies so a seed writer flushing its WAL cannot race the first checkpoint.
            let seedCoach = stagedLegacy.deletingLastPathComponent().appendingPathComponent("seed-coach.store")
            let split = try CloudSyncRestoration.makeContainer(legacyURL: stagedLegacy, coachURL: seedCoach, cloudKitMode: .none)
            split.mainContext.insert(WeightEntry(weight: 79, weightUnit: "kg"))
            let meal = CoachNutritionLog()
            meal.protein = 147
            split.mainContext.insert(meal)
            try split.mainContext.save()
            try snapshotFixture(stagedLegacy, to: history, writer: split)
            try snapshotFixture(seedCoach, to: coach, writer: split)
        }
        let stagedBefore = try CoachLocalOwnership.rawCheckpoint(coach).identity
        guard let prepared = RetainedHistoryRecovery.candidates(legacy: stagedLegacy, root: stagedRoot)
            .first(where: { $0.url == history }) else {
            throw CoachRepositoryError.invalidValue("missing prepared history")
        }
        try require(prepared.coachURL == coach && prepared.summary.contains("1 Coach record"),
                    "prepared history shows its own Coach data")
        let restored = try await RetainedHistoryRecovery.recover(prepared, root: stagedRoot)
        try require(try restored.container.mainContext.fetch(FetchDescriptor<CoachNutritionLog>()).first?.protein == 147
                    && restored.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).first?.weight == 79,
                    "both halves of a prepared history survive recovery")
        try require(try CoachLocalOwnership.rawCheckpoint(coach).identity == stagedBefore,
                    "prepared Coach data is copied without changing the source")

        // A completed split makes the live stores authoritative. Its retained
        // full snapshot must not resurrect records deleted after completion.
        let (completedLegacy, completedRoot) = try paths("completed-with-identity-error")
        let removedID = try seedLegacy(at: completedLegacy)
        let full = try CoachLocalOwnership.newStagingStore(root: completedRoot)
        try CoachLocalOwnership.copyStore(from: completedLegacy, to: full)
        try CoachLocalOwnership.copyAuxiliaryFiles(from: completedLegacy, to: full)
        try CloudSyncRestoration.prepareClosedLocalStore(at: full, modelTypes: PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        try CoachLocalOwnership.select(full, legacy: completedLegacy, root: completedRoot)
        let currentCoach = try CloudSyncRestoration.prepare(legacyURL: completedLegacy, ownershipRoot: completedRoot)
        let currentID = UUID()
        // This case tests the live pair named by the journal. Keep its writer
        // open until recovery has verified both originals.
        let live = try CloudSyncRestoration.makeContainer(legacyURL: completedLegacy, coachURL: currentCoach, cloudKitMode: .none)
        for row in try live.mainContext.fetch(FetchDescriptor<WeightEntry>()) { live.mainContext.delete(row) }
        live.mainContext.insert(WeightEntry(id: currentID, weight: 91, weightUnit: "kg"))
        let nutrition = CoachNutritionLog()
        nutrition.protein = 190
        live.mainContext.insert(nutrition)
        try live.mainContext.save()
        let journalURL = completedRoot.appendingPathComponent("iCloudRestoration/restoration.json")
        guard var journal = try JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as? [String: Any] else {
            throw CoachRepositoryError.invalidValue("completed recovery journal fixture is missing")
        }
        journal["historyStoreID"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: journal).write(to: journalURL)
        let changedJournal = try Data(contentsOf: journalURL)
        let currentBefore = try CoachLocalOwnership.rawCheckpoint(completedLegacy).identity
        let coachBefore = try CoachLocalOwnership.rawCheckpoint(currentCoach).identity
        let completed = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: completedLegacy, ownershipRoot: completedRoot)
        await completed.prepareStorageIfNeeded()
        try require(completed.storageError == nil && completed.isUsingRecoveredHistory,
                    "a stale completed-journal identity does not hide current readable stores")
        let weights = try completed.container.mainContext.fetch(FetchDescriptor<WeightEntry>())
        try require(weights.count == 1 && weights.first?.id == currentID && !weights.contains { $0.id == removedID },
                    "current edits and deletions win over retained pre-restoration snapshots")
        try require(try completed.container.mainContext.fetch(FetchDescriptor<CoachNutritionLog>()).first?.protein == 190,
                    "current Coach records are recovered alongside activity history")
        try require(try CoachLocalOwnership.rawCheckpoint(completedLegacy).identity == currentBefore
                    && CoachLocalOwnership.rawCheckpoint(currentCoach).identity == coachBefore
                    && Data(contentsOf: journalURL) == changedJournal,
                    "both active originals and their journal stay unchanged")
        withExtendedLifetime(live) {}
        completed.loadRetainedHistoryCandidates()
        guard let older = completed.retainedHistoryCandidates.first(where: { $0.url == full }) else {
            throw CoachRepositoryError.invalidValue("older history was not available for explicit review")
        }
        try await completed.importReviewedRetainedCopy(older, includePhotos: false)
        let reviewedWeights = try completed.container.mainContext.fetch(FetchDescriptor<WeightEntry>())
        try require(Set(reviewedWeights.map(\.id)) == [removedID, currentID],
                    "explicit review can restore an older missing record without replacing current history")
        try require(reviewedWeights.first { $0.id == currentID }?.weight == 91
                    && completed.container.mainContext.fetch(FetchDescriptor<CoachNutritionLog>()).first?.protein == 190,
                    "reviewed import keeps current values and additional Coach entries")
        let reviewedSelection = try Data(contentsOf: completedRoot.appendingPathComponent("RecoveredHistory/selection.json"))
        try await completed.importReviewedRetainedCopy(older, includePhotos: false)
        try require(try completed.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).count == 2
                    && Data(contentsOf: completedRoot.appendingPathComponent("RecoveredHistory/selection.json")) == reviewedSelection,
                    "repeat reviewed import is idempotent and never selects the temporary export copy")

        let (ambiguousLegacy, ambiguousRoot) = try paths("ambiguous-retained-copy")
        _ = try seedLegacy(at: ambiguousLegacy)
        let saved = try CoachLocalOwnership.newStagingStore(root: ambiguousRoot)
        try CoachLocalOwnership.copyStore(from: ambiguousLegacy, to: saved)
        try CoachLocalOwnership.copyAuxiliaryFiles(from: ambiguousLegacy, to: saved)
        try CloudSyncRestoration.prepareClosedLocalStore(at: saved, modelTypes: PersistenceController.legacyModelTypes + CoachPersistence.modelTypes)
        try Data("damaged selection".utf8).write(to: ambiguousRoot.appendingPathComponent("selection.json"))
        let ambiguous = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: ambiguousLegacy, ownershipRoot: ambiguousRoot)
        await ambiguous.prepareStorageIfNeeded()
        try require(ambiguous.storageError != nil && ambiguous.retainedHistoryCandidates.contains { $0.url == saved },
                    "ambiguous older copies are offered for review before an empty history")
        try require(!FileManager.default.fileExists(atPath: ambiguousRoot.appendingPathComponent("RecoveredHistory/selection.json").path),
                    "metadata ambiguity never silently chooses an older snapshot")
        let linked = ambiguousRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: saved.deletingLastPathComponent())
        try require(!RetainedHistoryRecovery.candidates(legacy: ambiguousLegacy, root: ambiguousRoot).contains { $0.url.path.hasPrefix(linked.path) },
                    "candidate discovery rejects linked storage directories")

        let (continuedLegacy, continuedRoot) = try paths("damaged-continuation-selection")
        try Data("synthetic unreadable original".utf8).write(to: continuedLegacy)
        let (continuedContainer, continuedStore) = try LocalHistoryContinuation.create(root: continuedRoot) { url in
            let schema = PersistenceController.coachSchema
            return try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.recoveredConfigurationName,
                schema: schema, url: url, cloudKitDatabase: .none)])
        }
        let continuedWeight = WeightEntry(weight: 93, weightUnit: "kg")
        continuedContainer.mainContext.insert(continuedWeight)
        try continuedContainer.mainContext.save()
        let continuedDirectory = continuedStore.deletingLastPathComponent()
        let originalPhotos = CoachPersistence.directory(for: continuedDirectory).appendingPathComponent("Photos")
        try CoachLocalOwnership.prepareDirectory(originalPhotos)
        let photoName = "\(UUID()).jpg"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { renderer in
            UIColor.systemBlue.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        guard let preservedPhoto = image.jpegData(compressionQuality: 0.9) else { throw CoachRepositoryError.invalidValue("synthetic JPEG") }
        try preservedPhoto.write(to: originalPhotos.appendingPathComponent(photoName))
        let originalRun = continuedDirectory.appendingPathComponent("ActiveRun/recovery.json")
        try CoachLocalOwnership.prepareDirectory(originalRun.deletingLastPathComponent())
        let run = RunRecoverySnapshot(sessionID: UUID(), startDate: Date(), duration: 60, distanceMeters: 100,
            distanceUnit: "km", activityType: "Run", plannedTarget: nil, points: [])
        let runBytes = try JSONEncoder().encode(run)
        try runBytes.write(to: originalRun)
        UserDefaults.standard.set(run.sessionID.uuidString, forKey: RunTracker.recoveryIdentityKey(for: continuedDirectory))
        defer { UserDefaults.standard.removeObject(forKey: RunTracker.recoveryIdentityKey(for: continuedDirectory)) }
        try Data("damaged continuation selection".utf8).write(to: continuedRoot.appendingPathComponent("ContinuedHistory/selection.json"))
        let continuedReview = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: continuedLegacy, ownershipRoot: continuedRoot)
        await continuedReview.prepareStorageIfNeeded()
        guard let continuedCandidate = continuedReview.retainedHistoryCandidates.first(where: { $0.url == continuedStore }) else {
            throw CoachRepositoryError.invalidValue("separate continued history was not offered for review")
        }
        await continuedReview.recoverRetainedCopy(continuedCandidate)
        try require(continuedReview.storageError == nil && continuedReview.isUsingRecoveredHistory,
                    "readable separate history can be recovered despite its damaged selection")
        let continuedReopened = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: continuedLegacy, ownershipRoot: continuedRoot)
        try require(continuedReopened.storageError == nil
                    && continuedReopened.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).first?.id == continuedWeight.id,
                    "the reviewed recovery takes precedence over the damaged older continuation on relaunch")
        guard let recoveredDirectory = LocalHistoryContinuation.activeDirectory, recoveredDirectory != continuedDirectory else {
            throw CoachRepositoryError.invalidValue("recovered history must isolate its writable assets")
        }
        defer { UserDefaults.standard.removeObject(forKey: RunTracker.recoveryIdentityKey(for: recoveredDirectory)) }
        let recoveredPhoto = try CoachPhotoStore.assetURL(for: photoName)
        let recoveredRun = recoveredDirectory.appendingPathComponent("ActiveRun/recovery.json")
        try require(try Data(contentsOf: recoveredPhoto) == preservedPhoto && Data(contentsOf: recoveredRun) == runBytes
                    && UserDefaults.standard.string(forKey: RunTracker.recoveryIdentityKey(for: recoveredDirectory)) == run.sessionID.uuidString,
                    "separate history recovers the original photo bytes, unfinished run, and its matching identity")
        try FileManager.default.removeItem(at: recoveredPhoto)
        try FileManager.default.removeItem(at: recoveredRun)
        try require(try Data(contentsOf: originalPhotos.appendingPathComponent(photoName)) == preservedPhoto && Data(contentsOf: originalRun) == runBytes,
                    "editing recovered assets never changes the retained photos or run checkpoint")

        let (newLegacy, newRoot) = try paths("new-history-after-damaged-recovery-selection")
        try Data("synthetic unreadable original".utf8).write(to: newLegacy)
        let recoveryFolder = newRoot.appendingPathComponent("RecoveredHistory")
        try CoachLocalOwnership.prepareDirectory(recoveryFolder)
        let damagedMarker = Data("synthetic unreadable recovered selection".utf8)
        try damagedMarker.write(to: recoveryFolder.appendingPathComponent("selection.json"))
        let newHistory = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: newLegacy, ownershipRoot: newRoot)
        await newHistory.prepareStorageIfNeeded()
        await newHistory.continueWithNewLocalHistory()
        try require(newHistory.storageError == nil && newHistory.isUsingContinuedHistory,
                    "an explicit separate-history choice can supersede a damaged recovery marker")
        let newWeight = WeightEntry(weight: 94, weightUnit: "kg")
        newHistory.container.mainContext.insert(newWeight)
        try newHistory.container.mainContext.save()
        let newReopened = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: newLegacy, ownershipRoot: newRoot)
        try require(newReopened.storageError == nil && newReopened.isUsingContinuedHistory
                    && newReopened.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).first?.id == newWeight.id,
                    "the superseded marker cannot block new saved entries on the next launch")
        let superseded = try FileManager.default.contentsOfDirectory(at: recoveryFolder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("selection-superseded-") }
        try require(try superseded.map { try Data(contentsOf: $0) } == damagedMarker,
                    "superseding a damaged selection retains its exact bytes")

        // A continuation selected in 2.5.3 can merge reviewed rows into the
        // same writable history, keeping both original files and newer entries.
        let olderDirectory = newRoot.appendingPathComponent("ContinuedHistory/\(UUID().uuidString)", isDirectory: true)
        try CoachLocalOwnership.prepareDirectory(olderDirectory)
        let olderStore = olderDirectory.appendingPathComponent("default.store")
        let olderWeightID = UUID()
        let photoID: UUID
        let photoBytes: Data
        let activeDirectory = LocalHistoryContinuation.activeDirectory
        do {
            let schema = PersistenceController.coachSchema
            let olderSeed = olderDirectory.appendingPathComponent("fixture-older.store")
            let older = try ModelContainer(for: schema, configurations: [ModelConfiguration(CoachPersistence.recoveredConfigurationName,
                schema: schema, url: olderSeed, cloudKitDatabase: .none)])
            older.mainContext.insert(WeightEntry(id: olderWeightID, weight: 90, weightUnit: "kg"))
            try older.mainContext.save()
            LocalHistoryContinuation.activate(storeURL: olderStore)
            defer { LocalHistoryContinuation.activate(storeURL: activeDirectory?.appendingPathComponent("default.store")) }
            let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { renderer in
                UIColor.systemPurple.setFill()
                renderer.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
            }
            guard let jpeg = image.jpegData(compressionQuality: 0.9) else { throw CoachRepositoryError.invalidValue("synthetic JPEG") }
            photoID = try await CoachRepository(context: older.mainContext).importPhoto(data: jpeg, observedAt: Date(), pose: "synthetic")
            photoBytes = try Data(contentsOf: CoachPhotoStore.assetURL(for: "\(photoID.uuidString).jpg"))
            try snapshotFixture(olderSeed, to: olderStore, writer: older)
        }
        newReopened.loadRetainedHistoryCandidates()
        let candidatesBeforeReview = newReopened.retainedHistoryCandidates.map(\.id).sorted()
        guard let olderHistory = newReopened.retainedHistoryCandidates.first(where: { $0.url == olderStore }) else {
            throw CoachRepositoryError.invalidValue("older history is missing from continuation review")
        }
        try await newReopened.importReviewedRetainedCopy(olderHistory, includePhotos: false)
        try require(try newReopened.container.mainContext.fetch(FetchDescriptor<CoachProgressPhoto>()).isEmpty,
                    "excluding photos adds records without importing a photo or its metadata")
        try await newReopened.importReviewedRetainedCopy(olderHistory, includePhotos: true)
        try require(try LocalHistoryContinuation.activeDirectory == activeDirectory
                    && Data(contentsOf: CoachPhotoStore.assetURL(for: "\(photoID.uuidString).jpg")) == photoBytes
                    && newReopened.container.mainContext.fetch(FetchDescriptor<CoachProgressPhoto>()).map(\.id) == [photoID],
                    "reviewed photos import from the older continuation into the active continuation with exact bytes and identity")
        let combined = PersistenceController(restoringCloudKit: .none, inMemory: false,
            legacyStore: newLegacy, ownershipRoot: newRoot)
        try require(try combined.isUsingContinuedHistory
                    && Set(combined.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).map(\.id)) == [newWeight.id, olderWeightID],
                    "a reviewed import into separate history preserves both old and new entries after relaunch")
        combined.loadRetainedHistoryCandidates()
        try require(combined.retainedHistoryCandidates.map(\.id).sorted() == candidatesBeforeReview,
                    "reviewing a copy never creates another retained history candidate")

        let continuationMarker = newRoot.appendingPathComponent("ContinuedHistory/selection.json")
        let intactSelection = try Data(contentsOf: continuationMarker)
        try Data("temporarily unreadable selection".utf8).write(to: continuationMarker)
        let retryContinuation = PersistenceController(restoringCloudKit: .none, inMemory: false, legacyStore: newLegacy, ownershipRoot: newRoot)
        await retryContinuation.prepareStorageIfNeeded()
        try intactSelection.write(to: continuationMarker)
        await retryContinuation.retryHistoryRecovery()
        try require(try retryContinuation.isUsingContinuedHistory && retryContinuation.storageError == nil
                    && Set(retryContinuation.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).map(\.id)) == [newWeight.id, olderWeightID],
                    "Retry opens the existing separate history when its selection becomes readable")

        let (retryLegacy, retryRoot) = try paths("temporary-lock")
        let retryID = try seedLegacy(at: retryLegacy)
        var held: CoachLocalOwnership.MigrationLock? = try CoachLocalOwnership.MigrationLock(root: retryRoot)
        let retry = PersistenceController(restoringCloudKit: .none, inMemory: false, legacyStore: retryLegacy, ownershipRoot: retryRoot)
        await retry.prepareStorageIfNeeded()
        try require(retry.storageError != nil, "a busy storage owner remains retryable without switching history")
        withExtendedLifetime(held) {}
        held = nil
        await retry.retryHistoryRecovery()
        try require(retry.storageError == nil && !retry.isUsingRecoveredHistory,
                    "retry reopens normal storage after a temporary lock clears")
        try require(try retry.container.mainContext.fetch(FetchDescriptor<WeightEntry>()).first?.id == retryID,
                    "retry preserves the existing record rather than allocating empty history")
        return checks
    }
}
#endif
