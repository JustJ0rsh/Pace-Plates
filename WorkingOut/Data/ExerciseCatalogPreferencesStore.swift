import Foundation
import Observation

/// Device-local picker preferences (Saved bookmarks, custom equipment overrides, and hidden items).
/// Stored strictly outside both SwiftData stores, CloudKit sync, CoachLocalOwnership, and raw
/// restoration checkpoints so picker interactions never mutate synced history or storage digests.
@MainActor
@Observable
final class ExerciseCatalogPreferencesStore {
    static let shared = ExerciseCatalogPreferencesStore()

    struct Payload: Codable, Sendable, Equatable {
        var version: Int = 1
        var savedNormalizedNames: [String] = []
        var customEquipmentByNormalizedName: [String: String] = [:]
        var hiddenNormalizedNames: [String] = []
    }

    private let fileURL: URL
    private(set) var errorMessage: String?
    @ObservationIgnored private var lastRead: Data?
    @ObservationIgnored private var committed = Payload()
    @ObservationIgnored private var canWrite = false
    private(set) var savedNames: Set<String> = []
    private(set) var customEquipment: [String: ExerciseEquipment] = [:]
    private(set) var hiddenNames: Set<String> = []

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        reload()
    }

    static func defaultFileURL() -> URL {
        #if DEBUG
        if AppLaunchConfiguration.current.isUITest {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("UITestExerciseCatalog/preferences.json")
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("ExerciseCatalog", isDirectory: true)
            .appendingPathComponent("preferences.json", isDirectory: false)
    }

    func isSaved(normalizedName: String) -> Bool {
        savedNames.contains(normalizedName)
    }

    func setSaved(_ saved: Bool, for normalizedName: String) {
        guard canWrite, !normalizedName.isEmpty else { return }
        if saved {
            savedNames.insert(normalizedName)
        } else {
            savedNames.remove(normalizedName)
        }
        persist()
    }

    func toggleSaved(normalizedName: String) {
        setSaved(!isSaved(normalizedName: normalizedName), for: normalizedName)
    }

    func equipmentOverride(for normalizedName: String) -> ExerciseEquipment? {
        customEquipment[normalizedName]
    }

    func setEquipmentOverride(_ equipment: ExerciseEquipment?, for normalizedName: String) {
        guard canWrite, !normalizedName.isEmpty else { return }
        if let equipment {
            customEquipment[normalizedName] = equipment
        } else {
            customEquipment.removeValue(forKey: normalizedName)
        }
        persist()
    }

    func isHidden(normalizedName: String) -> Bool {
        hiddenNames.contains(normalizedName)
    }

    func setHidden(_ hidden: Bool, for normalizedName: String) {
        guard canWrite, !normalizedName.isEmpty else { return }
        if hidden {
            // Hiding never erases the bookmark: restoring a hidden exercise brings its Saved state back.
            hiddenNames.insert(normalizedName)
        } else {
            hiddenNames.remove(normalizedName)
        }
        persist()
    }

    /// Moves every device-local preference (bookmark, equipment tag, hidden flag) from one
    /// normalized key to another, e.g. after renaming a custom exercise. No-op when equal.
    func migrateKey(from oldKey: String, to newKey: String) {
        guard canWrite, !oldKey.isEmpty, !newKey.isEmpty, oldKey != newKey else { return }
        if savedNames.remove(oldKey) != nil { savedNames.insert(newKey) }
        if hiddenNames.remove(oldKey) != nil { hiddenNames.insert(newKey) }
        if let equipment = customEquipment.removeValue(forKey: oldKey) { customEquipment[newKey] = equipment }
        persist()
    }

    func clearAll() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            // Already absent.
        }
        committed = Payload()
        apply(committed)
        lastRead = nil
        canWrite = true
        errorMessage = nil
    }

    private func readData() throws -> Data? {
        do { return try Data(contentsOf: fileURL) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func reload() {
        canWrite = false
        do {
            let data = try readData()
            let payload = try data.map { try JSONDecoder().decode(Payload.self, from: $0) } ?? Payload()
            guard payload.version == 1 else {
                errorMessage = "These exercise preferences use an unsupported version. The file was kept."
                return
            }
            committed = payload
            apply(payload)
            lastRead = data
            canWrite = true
            errorMessage = nil
        } catch {
            errorMessage = "Couldn’t read exercise preferences. Your saved file was kept."
        }
    }

    private func apply(_ decoded: Payload) {
        savedNames = Set(decoded.savedNormalizedNames.filter { !$0.isEmpty })
        hiddenNames = Set(decoded.hiddenNormalizedNames.filter { !$0.isEmpty })
        var equipmentMap: [String: ExerciseEquipment] = [:]
        for (key, raw) in decoded.customEquipmentByNormalizedName {
            if let eq = ExerciseEquipment(rawValue: raw), !key.isEmpty {
                equipmentMap[key] = eq
            }
        }
        customEquipment = equipmentMap
    }

    private func persist() {
        let payload = Payload(
            version: 1,
            savedNormalizedNames: savedNames.sorted(),
            customEquipmentByNormalizedName: Dictionary(
                uniqueKeysWithValues: customEquipment.map { ($0.key, $0.value.rawValue) }
            ),
            hiddenNormalizedNames: hiddenNames.sorted()
        )
        let dir = fileURL.deletingLastPathComponent()
        do {
            guard try readData() == lastRead else {
                apply(committed)
                reload()
                if canWrite { errorMessage = "Exercise preferences changed on disk. They were reloaded. Try the change again." }
                return
            }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(resourceValues)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

            committed = payload
            lastRead = data
            errorMessage = nil
            var mutableFile = fileURL
            try? mutableFile.setResourceValues(resourceValues)
        } catch {
            apply(committed)
            reload()
            if canWrite { errorMessage = "Couldn’t save exercise preferences. Your changes were not applied." }
        }
    }
}
