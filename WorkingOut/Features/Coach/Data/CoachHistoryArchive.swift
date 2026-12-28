import Foundation
import CryptoKit

/// A deliberately simple, uncompressed stream: magic, manifest byte count,
/// space-padded manifest, bounded record JSON, then declared image bytes in manifest order.
/// There are no directory, link, or executable entries in this format.
enum CoachHistoryArchive {
    static let magic = Data("PACECOACH5\n".utf8)
    static let physicalMagic = Data("PACECOACH6\n".utf8)
    /// About four times a ten-year history. Runs' routes stay on disk; `BackupFile`
    /// separately limits the rest, which is held in memory.
    static let maxRecords = 1_024 * 1_024 * 1_024
    static let maxAsset = 25 * 1_024 * 1_024
    static let maxEntries = 10_000
    static let maxTotal: Int64 = 2 * 1_024 * 1_024 * 1_024
    static let maxManifest = 4 * 1_024 * 1_024
    static var restoreDirectory: URL { CoachPersistence.directory.appendingPathComponent("RestoreStaging", isDirectory: true) }

    struct Entry: Codable, Sendable {
        let path: String
        let bytes: Int
        let digest: String
    }
    struct Manifest: Codable, Sendable {
        let format: String
        let version: Int
        let photosIncluded: Bool
        let records: Entry
        let assets: [Entry]
    }
    struct Journal: Codable, Sendable {
        let id: UUID
        let manifest: Manifest
        var state: String
    }
    enum ArchiveError: LocalizedError {
        case invalid(String), exceedsLimit(String), missingAsset(String), historyChanged
        var errorDescription: String? {
            switch self {
            case .invalid(let reason): return "The backup is invalid: \(reason). No records were restored."
            case .exceedsLimit(let reason): return "This backup exceeds the \(reason) limit. Choose export without photos if needed."
            case .missingAsset(let key): return "The backup photo \(key) is missing or damaged. A full restore requires every referenced photo."
            case .historyChanged: return "Your history changed while it was being read. Try again."
            }
        }
    }

    static func export(_ snapshot: BackupFile, includePhotos: Bool, photoDirectory: URL = CoachPhotoStore.directory) throws -> URL {
        let file = try BackupPhysicalGraph.upgradingLegacy(snapshot)
        try file.validateForRestore()
        let archiveMagic = file.formatVersion == 6 ? physicalMagic : magic
        let photoGroups = Dictionary(grouping: file.coach?.photos ?? [], by: \.assetKey)
        var photos: [CoachBackupGraph.CoachProgressPhotoSnapshot] = []
        for key in photoGroups.keys.sorted() {
            let group = photoGroups[key]!, photo = group[0]
            guard group.allSatisfy({ $0.digest == photo.digest && $0.byteCount == photo.byteCount
                && $0.pixelWidth == photo.pixelWidth && $0.pixelHeight == photo.pixelHeight
                && $0.contentType == photo.contentType }) else { throw ArchiveError.invalid("A photo asset has conflicting metadata") }
            photos.append(photo)
        }
        guard includePhotos || photos.isEmpty else { throw ArchiveError.invalid("Photo records require included image assets") }
        guard photos.count + 1 <= maxEntries else { throw ArchiveError.exceedsLimit("10,000 entries") }
        var entries: [Entry] = []
        var total: Int64 = 0
        for photo in photos {
            let url = try CoachPhotoStore.assetURL(for: photo.assetKey, in: photoDirectory)
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let count = values.fileSize,
                  count == photo.byteCount, count <= maxAsset else { throw ArchiveError.missingAsset(photo.assetKey) }
            let digest = try digestFile(url, expectedBytes: count)
            guard digest == photo.digest else { throw ArchiveError.missingAsset(photo.assetKey) }
            entries.append(Entry(path: "photos/\(photo.assetKey)", bytes: count, digest: digest))
            total += Int64(count)
            guard total <= maxTotal else { throw ArchiveError.exceedsLimit("2 GiB archive") }
        }
        // The manifest comes first but describes records that are still being written.
        // Reserve room for it, then pad it with spaces, which JSON allows.
        func manifestData(records: Entry) throws -> Data {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(Manifest(format: "pace-and-plates.history", version: file.formatVersion == 6 ? 6 : 5,
                                               photosIncluded: includePhotos, records: records, assets: entries))
        }
        let reserved = try manifestData(records: Entry(path: "records.json", bytes: maxRecords, digest: String(repeating: "0", count: 64))).count
        guard reserved <= maxManifest else { throw ArchiveError.exceedsLimit("manifest size") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pace&Plates-Backup-\(UUID().uuidString).pacebackup")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        do {
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            try output.write(contentsOf: archiveMagic)
            var length = UInt64(reserved).bigEndian
            try withUnsafeBytes(of: &length) { try output.write(contentsOf: Data($0)) }
            try output.write(contentsOf: Data(count: reserved))
            var hash = SHA256(), recordBytes = 0, buffer = Data()
            func flush() throws { try output.write(contentsOf: buffer); hash.update(data: buffer); buffer.removeAll(keepingCapacity: true) }
            try file.writeRecords { piece in
                recordBytes += piece.count
                guard recordBytes <= maxRecords else { throw ArchiveError.exceedsLimit("1 GiB record JSON") }
                guard total + Int64(recordBytes + reserved + magic.count + 8) <= maxTotal else { throw ArchiveError.exceedsLimit("2 GiB complete archive") }
                buffer.append(piece)
                if buffer.count >= 1_048_576 { try flush() }
            }
            try flush()
            for entry in entries {
                let key = String(entry.path.dropFirst("photos/".count))
                try stream(from: CoachPhotoStore.assetURL(for: key, in: photoDirectory), to: output, expectedBytes: entry.bytes, expectedDigest: entry.digest)
            }
            var manifest = try manifestData(records: Entry(path: "records.json", bytes: recordBytes, digest: hexDigest(hash)))
            manifest.append(Data(repeating: UInt8(ascii: " "), count: reserved - manifest.count))
            try output.seek(toOffset: UInt64(magic.count + 8)); try output.write(contentsOf: manifest)
            try Task.checkCancellation()
            try output.synchronize(); try output.close(); try CoachPersistence.protect(url)
            return url
        } catch { try? FileManager.default.removeItem(at: url); throw error }
    }

    static func prepareImport(from url: URL) throws -> CoachPreparedRestore {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ArchiveError.invalid("Expected a regular backup file") }
        if let count = values.fileSize, Int64(count) > maxTotal { throw ArchiveError.exceedsLimit("2 GiB input") }
        let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
        let prefix = try input.read(upToCount: magic.count) ?? Data()
        if prefix != magic && prefix != physicalMagic {
            try input.seek(toOffset: 0)
            let original = try readRecords(input)
            let file = try BackupPhysicalGraph.upgradingLegacy(original)
            try file.validateForRestore()
            guard file.coach?.photos.isEmpty != false else { throw ArchiveError.invalid("Photo records require an archive with image assets") }
            return CoachPreparedRestore(file: file, directory: nil, manifest: nil)
        }
        let lengthData = try readExactly(input, count: 8)
        let length = lengthData.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0 && length <= UInt64(maxManifest) else { throw ArchiveError.exceedsLimit("manifest size") }
        let manifest = try JSONDecoder().decode(Manifest.self, from: readExactly(input, count: Int(length)))
        try validate(manifest)
        guard (prefix == physicalMagic) == (manifest.version == 6) else { throw ArchiveError.invalid("Archive version does not match its header") }
        let id = UUID(); let stage = restoreDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try CoachPersistence.protect(stage, isDirectory: true)
            let recordsURL = stage.appendingPathComponent("records.json")
            try Data().write(to: recordsURL, options: .completeFileProtectionUnlessOpen)
            let records = try FileHandle(forUpdating: recordsURL); defer { try? records.close() }
            try copyExactly(from: input, to: records, entry: manifest.records, mismatch: .invalid("Record digest does not match"))
            try records.synchronize(); try records.seek(toOffset: 0)
            let original = try readRecords(records)
            guard (original.formatVersion == 6) == (manifest.version == 6) else { throw ArchiveError.invalid("Record version does not match its manifest") }
            let file = try BackupPhysicalGraph.upgradingLegacy(original)
            try file.validateForRestore()
            let photos = file.coach?.photos ?? []
            guard Set(photos.map { "photos/\($0.assetKey)" }) == Set(manifest.assets.map(\.path)), manifest.photosIncluded || photos.isEmpty else { throw ArchiveError.invalid("Photo manifest does not match records") }
            for photo in photos {
                guard let entry = manifest.assets.first(where: { $0.path == "photos/\(photo.assetKey)" }), entry.bytes == photo.byteCount, entry.digest == photo.digest else { throw ArchiveError.missingAsset(photo.assetKey) }
            }
            var total = Int64(manifest.records.bytes) + Int64(length) + Int64(magic.count + 8)
            for entry in manifest.assets {
                let key = String(entry.path.dropFirst("photos/".count)); let destination = stage.appendingPathComponent(key)
                try copyExactly(input: input, to: destination, entry: entry)
                try CoachPhotoStore.verifyRetainedFile(destination)
                total += Int64(entry.bytes); guard total <= maxTotal else { throw ArchiveError.exceedsLimit("2 GiB expanded bytes") }
            }
            guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw ArchiveError.invalid("Unexpected trailing archive entries") }
            // Until the database commit is durable, a relaunch rolls back
            // copied assets that have no committed metadata. If the save already
            // succeeded, the reference check retains those assets instead.
            let journal = Journal(id: id, manifest: manifest, state: "rollback")
            try JSONEncoder().encode(journal).write(to: stage.appendingPathComponent("journal.json"), options: [.atomic, .completeFileProtectionUnlessOpen])
            return CoachPreparedRestore(file: file, directory: stage, manifest: manifest)
        } catch { try? FileManager.default.removeItem(at: stage); throw error }
    }

    static func pendingRestores() throws -> [CoachPreparedRestore] {
        guard FileManager.default.fileExists(atPath: restoreDirectory.path) else { return [] }
        let folders = try FileManager.default.contentsOfDirectory(at: restoreDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var result: [CoachPreparedRestore] = []
        for folder in folders {
            guard UUID(uuidString: folder.lastPathComponent) != nil else { continue }
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw ArchiveError.invalid("Unexpected restore staging item") }
            let journalURL = folder.appendingPathComponent("journal.json")
            // An interrupted extraction has not installed files or touched the database.
            guard FileManager.default.fileExists(atPath: journalURL.path) else { try FileManager.default.removeItem(at: folder); continue }
            let journal = try JSONDecoder().decode(Journal.self, from: boundedFile(journalURL, limit: maxManifest))
            try validate(journal.manifest)
            let recordsURL = folder.appendingPathComponent("records.json")
            let damaged = ArchiveError.invalid("Pending restore records are damaged")
            do { guard try digestFile(recordsURL, expectedBytes: journal.manifest.records.bytes) == journal.manifest.records.digest else { throw damaged } }
            catch is ArchiveError { throw damaged }
            let records = try FileHandle(forReadingFrom: recordsURL); defer { try? records.close() }
            let original = try readRecords(records)
            guard (original.formatVersion == 6) == (journal.manifest.version == 6) else { throw ArchiveError.invalid("Pending record version does not match its manifest") }
            let file = try BackupPhysicalGraph.upgradingLegacy(original)
            try file.validateForRestore()
            for entry in journal.manifest.assets {
                let key = String(entry.path.dropFirst("photos/".count))
                guard try digestFile(folder.appendingPathComponent(key), expectedBytes: entry.bytes) == entry.digest else { throw ArchiveError.missingAsset(key) }
            }
            guard ["validated", "rollback"].contains(journal.state) else { throw ArchiveError.invalid("Unknown restore journal state") }
            result.append(CoachPreparedRestore(file: file, directory: folder, manifest: journal.manifest, rollbackOnly: journal.state == "rollback"))
        }
        return result
    }

    private static func validate(_ manifest: Manifest) throws {
        guard manifest.format == "pace-and-plates.history", (5...6).contains(manifest.version),
              manifest.records.path == "records.json", manifest.records.bytes > 0,
              manifest.records.bytes <= maxRecords, manifest.assets.count + 1 <= maxEntries,
              Set(manifest.assets.map(\.path)).count == manifest.assets.count else { throw ArchiveError.invalid("Unsupported or duplicate manifest entries") }
        var total = Int64(manifest.records.bytes)
        for entry in manifest.assets {
            guard entry.path.hasPrefix("photos/"), CoachPhotoStore.isSafeAssetKey(String(entry.path.dropFirst(7))),
                  entry.bytes > 0, entry.bytes <= maxAsset, entry.digest.count == 64,
                  entry.digest.allSatisfy({ $0.isHexDigit }) else { throw ArchiveError.invalid("Unsafe asset path, size, or digest") }
            total += Int64(entry.bytes)
            guard total <= maxTotal else { throw ArchiveError.exceedsLimit("2 GiB expanded bytes") }
        }
    }

    private static func readExactly(_ file: FileHandle, count: Int) throws -> Data {
        var data = Data(); data.reserveCapacity(count)
        while data.count < count {
            try Task.checkCancellation()
            let chunk = try file.read(upToCount: min(1_048_576, count - data.count)) ?? Data()
            guard !chunk.isEmpty else { throw ArchiveError.invalid("Truncated data") }; data.append(chunk)
        }
        return data
    }
    private static func readRecords(_ file: FileHandle) throws -> BackupFile {
        var count = 0
        return try BackupFile.readRecords {
            try Task.checkCancellation()
            guard let piece = try file.read(upToCount: 1_048_576), !piece.isEmpty else { return nil }
            count += piece.count
            guard count <= maxRecords else { throw ArchiveError.exceedsLimit("1 GiB record JSON") }
            return piece
        }
    }
    private static func readBounded(_ file: FileHandle, limit: Int) throws -> Data {
        var data = Data()
        while true {
            try Task.checkCancellation()
            let chunk = try file.read(upToCount: min(1_048_576, limit - data.count + 1)) ?? Data()
            if chunk.isEmpty { return data }
            guard data.count + chunk.count <= limit else { throw ArchiveError.exceedsLimit("restore journal size") }; data.append(chunk)
        }
    }
    private static func boundedFile(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ArchiveError.invalid("Unsafe staging file") }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        return try readBounded(handle, limit: limit)
    }
    static func digestFile(_ url: URL, expectedBytes: Int) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == expectedBytes else { throw ArchiveError.missingAsset(url.lastPathComponent) }
        let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
        var hash = SHA256(); var read = 0
        while read < expectedBytes {
            try autoreleasepool { let chunk = try readExactly(input, count: min(1_048_576, expectedBytes - read)); hash.update(data: chunk); read += chunk.count }
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw ArchiveError.invalid("Asset grew while reading") }
        return hexDigest(hash)
    }
    private static func stream(from url: URL, to output: FileHandle, expectedBytes: Int, expectedDigest: String) throws {
        let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
        let entry = Entry(path: url.lastPathComponent, bytes: expectedBytes, digest: expectedDigest)
        try copyExactly(from: input, to: output, entry: entry, mismatch: .missingAsset(entry.path))
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw ArchiveError.missingAsset(entry.path) }
    }
    private static func copyExactly(input: FileHandle, to url: URL, entry: Entry) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let output = try FileHandle(forWritingTo: url); defer { try? output.close() }
        try copyExactly(from: input, to: output, entry: entry, mismatch: .missingAsset(entry.path))
        try output.synchronize()
        try CoachPersistence.protect(url)
    }
    private static func copyExactly(from input: FileHandle, to output: FileHandle, entry: Entry, mismatch: ArchiveError) throws {
        var hash = SHA256(); var read = 0
        while read < entry.bytes {
            try autoreleasepool {
                let chunk = try readExactly(input, count: min(1_048_576, entry.bytes - read)); hash.update(data: chunk); try output.write(contentsOf: chunk); read += chunk.count
            }
        }
        guard hexDigest(hash) == entry.digest else { throw mismatch }
    }
    private static func hexDigest(_ hash: SHA256) -> String { hash.finalize().map { String(format: "%02x", $0) }.joined() }
}

struct CoachPreparedRestore: Sendable {
    let file: BackupFile
    let directory: URL?
    let manifest: CoachHistoryArchive.Manifest?
    var rollbackOnly: Bool = false

    func markForRollback() throws {
        guard let directory, let manifest, let id = UUID(uuidString: directory.lastPathComponent),
              FileManager.default.fileExists(atPath: directory.path) else { return }
        let journal = CoachHistoryArchive.Journal(id: id, manifest: manifest, state: "rollback")
        try JSONEncoder().encode(journal).write(to: directory.appendingPathComponent("journal.json"), options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    /// Keep files referenced by already-committed records, including a prior
    /// completed restore. A failed import owns only unreferenced copied assets.
    func rollbackAssets(keeping referencedKeys: Set<String>) throws {
        guard let manifest else { return }
        for entry in manifest.assets {
            let key = String(entry.path.dropFirst("photos/".count))
            if let temporary = installationURL(for: key), FileManager.default.fileExists(atPath: temporary.path) {
                try FileManager.default.removeItem(at: temporary)
            }
            guard !referencedKeys.contains(key) else { continue }
            let destination = try CoachPhotoStore.assetURL(for: key)
            if FileManager.default.fileExists(atPath: destination.path) {
                // Never remove an unrelated pre-existing collision with other content.
                if (try? CoachHistoryArchive.digestFile(destination, expectedBytes: entry.bytes)) == entry.digest {
                    try FileManager.default.removeItem(at: destination)
                }
            }
        }
    }

    func installAssets() throws {
        guard let directory, let manifest else { return }
        try CoachPersistence.protect(CoachPhotoStore.directory, isDirectory: true)
        for entry in manifest.assets {
            let key = String(entry.path.dropFirst("photos/".count)); let destination = try CoachPhotoStore.assetURL(for: key)
            if FileManager.default.fileExists(atPath: destination.path) {
                guard try CoachHistoryArchive.digestFile(destination, expectedBytes: entry.bytes) == entry.digest else { throw CoachHistoryArchive.ArchiveError.invalid("An existing photo has different content") }
            } else {
                let staged = directory.appendingPathComponent(key)
                guard try CoachHistoryArchive.digestFile(staged, expectedBytes: entry.bytes) == entry.digest else { throw CoachHistoryArchive.ArchiveError.missingAsset(key) }
                guard let temporary = installationURL(for: key) else { throw CoachHistoryArchive.ArchiveError.invalid("Missing restore identity") }
                do {
                    if FileManager.default.fileExists(atPath: temporary.path) { try FileManager.default.removeItem(at: temporary) }
                    try FileManager.default.copyItem(at: staged, to: temporary)
                    try CoachPersistence.protect(temporary)
                    guard try CoachHistoryArchive.digestFile(temporary, expectedBytes: entry.bytes) == entry.digest else { throw CoachHistoryArchive.ArchiveError.missingAsset(key) }
                    // Rename a verified complete file on the same volume. Failed
                    // copies cannot leave a truncated final asset blocking retries.
                    try FileManager.default.moveItem(at: temporary, to: destination)
                } catch { try? FileManager.default.removeItem(at: temporary); throw error }
            }
        }
    }

    func installationURL(for key: String) -> URL? {
        guard let directory, let id = UUID(uuidString: directory.lastPathComponent), CoachPhotoStore.isSafeAssetKey(key) else { return nil }
        return CoachPhotoStore.directory.appendingPathComponent(".restore-\(id.uuidString)-\(key).partial")
    }

    /// After an atomic database save, replaying a retained journal is harmless:
    /// all records and assets have stable IDs and are restored idempotently.
    func discard() { if let directory { try? FileManager.default.removeItem(at: directory) } }
}
