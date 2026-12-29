// Compiled with the real backup, archive and model sources by run_backup_size_checks.py.
import CoreGraphics
import CoreLocation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

// Stand-ins for app types a backup never reaches: no Health, notification or run-tracking work.
struct AppLaunchConfiguration {
    static let current = AppLaunchConfiguration()
    let isUITest = true
    let shouldSkipAutomationSideEffects = true
}
@MainActor final class RunTracker {
    static let shared = RunTracker()
    nonisolated static func downsampleRouteForStorage(_ route: [CLLocation], maxPoints: Int, minDistance: Double) -> [CLLocation] { route }
    func checkpointForBackup(context: ModelContext) throws {}
}
enum CoachRepositoryError: Error { case invalidValue(String), localOwnershipRequired }
struct ElevationCalculator {
    static func calculateElevationMetrics(from coordinates: [RunCoordinate]) -> (ascent: Double, descent: Double, min: Double, max: Double)? { nil }
}

struct Profile {
    var workouts = 6, runs = 5, sets = 40, weights = 12, chats = 3, inbox = 4, routeBytes = 900
    static func years(_ years: Int) -> Profile {
        switch years {
        case 1: return Profile(workouts: 160, runs: 150, sets: 2_880, weights: 200, chats: 20, inbox: 100, routeBytes: 75_000)
        case 4: return Profile(workouts: 700, runs: 700, sets: 14_000, weights: 1_200, chats: 80, inbox: 500, routeBytes: 81_000)
        case 10: return Profile(workouts: 2_000, runs: 2_500, sets: 40_000, weights: 3_600, chats: 240, inbox: 1_500, routeBytes: 71_000)
        default: return Profile()
        }
    }
}

struct RNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@main struct BackupSizeChecks {
    @MainActor static var count = 0
    @MainActor static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) {
        guard (try? condition()) == true else { print("FAILED: \(message)"); exit(1) }
        count += 1
    }
    @discardableResult
    @MainActor static func rejects(_ message: String, containing text: String = "", _ body: () throws -> Void) -> Bool {
        do { try body() } catch {
            guard text.isEmpty || error.localizedDescription.contains(text) else { print("FAILED: \(message): \(error.localizedDescription)"); exit(1) }
            count += 1
            return true
        }
        print("FAILED: accepted \(message)"); exit(1)
    }

    static func id(_ kind: Int, _ n: Int) -> UUID { UUID(uuidString: String(format: "%08X-0000-4000-8000-%012X", kind, n))! }
    static let day = Date(timeIntervalSinceReferenceDate: 780_000_000)

    @MainActor static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-") }
        // Never touch a real Coach folder: the runner points the home folder somewhere disposable.
        // macOS ignores TMPDIR here, so point FileManager at the private temporary folder directly.
        if let folder = ProcessInfo.processInfo.environment["BACKUP_CHECK_ROOT"] {
            let temporary: @convention(block) (AnyObject) -> NSURL = { _ in NSURL(fileURLWithPath: folder + "/tmp", isDirectory: true) }
            class_replaceMethod(FileManager.self, #selector(getter: FileManager.temporaryDirectory), imp_implementationWithBlock(temporary), "@@:")
        }
        func plain(_ path: String) -> String { path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path }
        let root = plain(ProcessInfo.processInfo.environment["BACKUP_CHECK_ROOT"] ?? "")
        guard root.count > 8, [CoachPersistence.directory, temporaryDirectory].allSatisfy({ plain($0.path).hasPrefix(root) }) else {
            print("FAILED: storage is not isolated: \(CoachPersistence.directory.path) \(temporaryDirectory.path)"); exit(1)
        }
        do {
            switch arguments[0] {
            case "seed": try seed(at: url(arguments[1]), years: Int(arguments[2])!, repeated: arguments.contains("repeated"))
            case "export": await exportFile(from: url(arguments[1]), to: url(arguments[2]))
            case "import": await importFile(url(arguments[1]), into: url(arguments[2]))
            case "digest": for line in try digests(at: url(arguments[1])) { print(line) }
            #if !EARLIER
            case "checks": try await checks()
            case "edge": for (name, extra) in [("under", 0), ("over", 1)] { try writeEdgeFile(extra: extra, to: url(arguments[1]).appendingPathComponent("\(name).pacebackup")) }
            #endif
            default: print("Unknown command"); exit(2)
            }
        } catch { print("FAILED: \(error)"); exit(1) }
    }

    static func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
    static var temporaryDirectory: URL { FileManager.default.temporaryDirectory }

    // MARK: Stores

    @MainActor static func open(_ store: URL) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = Schema(PersistenceController.legacyModelTypes), coach = Schema(CoachPersistence.modelTypes)
        return try ModelContainer(for: Schema(PersistenceController.legacyModelTypes + CoachPersistence.modelTypes), configurations:
            ModelConfiguration(schema: legacy, url: store, cloudKitDatabase: .none),
            ModelConfiguration(CoachPersistence.configurationName, schema: coach, url: store.appendingPathExtension("coach"), cloudKitDatabase: .none))
    }

    static func route(_ bytes: Int, _ random: inout RNG) -> Data {
        var data = Data(capacity: bytes + 8)
        while data.count < bytes { withUnsafeBytes(of: random.next()) { data.append(contentsOf: $0) } }
        return data.prefix(bytes)
    }

    /// Every stored collection, with awkward text in the fields people type into.
    @MainActor static func fill(_ context: ModelContext, _ p: Profile, photo: CoachPreparedPhoto? = nil) throws {
        var random = RNG(state: 7)
        let awkward = #"Tempo "easy" \ [x], {y}: é 🏃 "exerciseLogs":[] "runningSessions":[{ "]}," "# + "\n\t"
        let definitions = (0..<30).map { ExerciseDefinition(id: id(1, $0), name: "Move \($0)", muscleGroup: "Legs", isUserDefined: $0 % 2 == 0) }
        definitions.forEach(context.insert)
        let workouts = (0..<p.workouts).map { n -> WorkoutSession in
            let row = WorkoutSession(id: id(2, n), date: day.addingTimeInterval(Double(n) * 80_000), notes: n % 3 == 0 ? awkward : nil, title: "Workout \(n)", executionStatus: .completed)
            row.healthCalories = Double(n) + 0.1; context.insert(row)
            return row
        }
        for n in 0..<p.sets {
            let row = ExerciseLog(id: id(3, n), reps: n % 12, weight: Double(n % 80) * 2.5, setNumber: n % 5, exerciseName: "Move \(n % 30)", exerciseOrder: n % 6, isCompleted: true)
            row.actualWeight = n % 2 == 0 ? Double(n % 80) * 2.5 : nil; row.notes = n % 50 == 0 ? awkward : nil
            context.insert(row)
            row.exerciseDefinition = definitions[n % 30]; row.workoutSession = workouts[n * p.workouts / p.sets]
        }
        for n in 0..<p.runs {
            let row = RunningSession(id: id(4, n), date: day.addingTimeInterval(Double(n) * 70_000), distance: 5 + Double(n % 9) / 7, distanceUnit: "km", duration: 1_500 + Double(n),
                                     notes: n % 4 == 0 ? awkward : nil, locations: n % 25 == 3 ? nil : route(p.routeBytes + n % 7, &random),
                                     healthWorkoutUUID: "run-\(n)", linkedHealthWorkoutUUIDsRaw: "run-\(n)", activityType: "running", avgHeartRate: 140.5)
            row.intervalResultsData = n % 5 == 0 ? Data([1, 2, 3]) : nil
            context.insert(row)
        }
        for n in 0..<p.weights {
            let row = WeightEntry(id: id(5, n), date: day.addingTimeInterval(Double(n) * 86_400), weight: 70 + Double(n % 40) / 10, weightUnit: "kg")
            row.sourceName = "Scale"; context.insert(row)
        }
        let plan = RunningPlan(id: id(6, 0), name: "10K", style: "hybrid", targetDistanceMeters: 10_000, primaryGoal: "finish", durationWeeks: 8, daysPerWeek: 3, startDate: day, createdAt: day, updatedAt: day, aiPrompt: awkward)
        context.insert(plan)
        for n in 0..<6 {
            let row = RunningPlanSession(id: id(7, n), weekIndex: n / 3, dayIndex: n % 3, sessionType: "easy", intensityLevel: "easy")
            context.insert(row); row.plan = plan
        }
        for n in 0..<p.chats { context.insert(AIConversation(id: id(8, n), date: day.addingTimeInterval(Double(n)), mode: "plan", goal: "g", prompt: awkward, response: String(repeating: "Reply \(n). ", count: 400), model: "m")) }
        let template = WorkoutTemplate(id: id(9, 0), title: "Template", createdDate: day, equipment: ["barbell"])
        context.insert(template)
        for n in 0..<4 { let row = TemplateExercise(id: id(10, n), name: "Move \(n)", order: n, sets: 3, reps: 8); context.insert(row); row.template = template }
        for n in 0..<p.inbox {
            let date = day.addingTimeInterval(Double(n) * 50_000)
            let health = HealthWorkoutInboxItem(id: id(11, n), healthWorkoutUUID: "strength-\(n)", startDate: date, endDate: date.addingTimeInterval(900), activityType: "strength", duration: 900)
            health.createdAt = day; context.insert(health)
            let cardio = CardioWorkoutInboxItem(id: id(12, n), healthWorkoutUUID: "cardio-\(n)", startDate: date, endDate: date.addingTimeInterval(900), activityType: "running", distanceMeters: 3_000, duration: 900)
            cardio.createdAt = day; context.insert(cardio)
        }
        let program = TrainingPlan(id: id(13, 0), title: "Block", goal: "Goal", source: "manual", status: "archived", startDate: day, createdAt: day, updatedAt: day)
        context.insert(program)
        for n in 0..<5 { let row = PlannedSession(id: id(14, n), title: "Day \(n)", activityType: "run", scheduledDate: day, weekIndex: 0, dayIndex: n); context.insert(row); row.plan = program }
        let revision = CoachPlanRevision(id: id(15, 0)); revision.planID = program.id; revision.documentData = route(3_000, &random); revision.createdAt = day; context.insert(revision)
        let execution = CoachSessionExecution(id: id(16, 0)); execution.plannedSessionID = id(14, 0); execution.statusRaw = "completed"; execution.startedAt = day; execution.updatedAt = day; context.insert(execution)
        let suggestion = CoachProgressionSuggestion(id: id(17, 0)); suggestion.planID = program.id; suggestion.createdAt = day; context.insert(suggestion)
        let target = CoachNutritionTargetPeriod(id: id(18, 0)); target.startCivilDate = "2026-01-01"; target.calories = 2_000; target.createdAt = day; context.insert(target)
        let nutrition = CoachNutritionLog(id: id(19, 0)); nutrition.civilDate = "2026-01-02"; nutrition.statusRaw = "final"; nutrition.createdAt = day; nutrition.updatedAt = day; context.insert(nutrition)
        let recovery = CoachRecoveryCheckIn(id: id(20, 0)); recovery.civilDate = "2026-01-02"; recovery.energy = 4; recovery.createdAt = day; recovery.updatedAt = day; context.insert(recovery)
        let waist = CoachWaistMeasurement(id: id(21, 0)); waist.value = 80; waist.observedAt = day; context.insert(waist)
        let review = CoachPhaseReview(id: id(22, 0)); review.planID = program.id; review.phaseID = "p"; context.insert(review)
        let mapping = CoachCalendarMapping(id: id(23, 0)); mapping.plannedSessionID = id(14, 0); mapping.eventID = "e"; context.insert(mapping)
        if let photo {
            let row = CoachProgressPhoto(id: photo.id)
            row.assetKey = photo.assetKey; row.pixelWidth = photo.width; row.pixelHeight = photo.height
            row.digest = photo.digest; row.byteCount = photo.byteCount; row.observedAt = day; row.createdAt = day
            context.insert(row)
        }
        try context.save()
    }

    /// `repeated` adds a second row with a used ID, which needs format version 6.
    @MainActor static func addRepeatedRun(_ context: ModelContext) throws {
        context.insert(RunningSession(id: id(4, 0), date: day, distance: 1, distanceUnit: "km", duration: 300, locations: Data([9, 8, 7]), activityType: "running"))
        try context.save()
    }

    @MainActor static func seed(at store: URL, years: Int, repeated: Bool) throws {
        let context = ModelContext(try open(store)); context.autosaveEnabled = false
        try fill(context, .years(years))
        if repeated { try addRepeatedRun(context) }
        print("seeded")
    }

    // MARK: Comparing histories

    /// One line per collection: its row count and a digest of its rows in ID order.
    static func digests(_ file: BackupFile) throws -> [String] {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func line<Row: Encodable>(_ name: String, _ rows: [Row]) throws -> String {
            let hashes = try rows.map { row in try autoreleasepool { SHA256.hash(data: try encoder.encode(row)).description } }.sorted()
            return "\(name) \(rows.count) \(SHA256.hash(data: Data(hashes.joined().utf8)))"
        }
        let coach = file.coach ?? CoachBackupGraph()
        return [
            try line("exerciseDefinitions", file.exerciseDefinitions), try line("workoutSessions", file.workoutSessions), try line("exerciseLogs", file.exerciseLogs),
            try line("runningSessions", file.runningSessions), try line("weightEntries", file.weightEntries), try line("runningPlans", file.runningPlans ?? []),
            try line("runningPlanSessions", file.runningPlanSessions ?? []), try line("aiConversations", file.aiConversations ?? []),
            try line("workoutTemplates", file.workoutTemplates ?? []), try line("templateExercises", file.templateExercises ?? []),
            try line("healthInbox", file.healthWorkoutInboxItems ?? []), try line("cardioInbox", file.cardioWorkoutInboxItems ?? []),
            try line("trainingPlans", coach.trainingPlans), try line("plannedSessions", coach.plannedSessions), try line("revisions", coach.revisions),
            try line("executions", coach.executions), try line("suggestions", coach.suggestions), try line("targets", coach.targets),
            try line("nutrition", coach.nutrition), try line("recovery", coach.recovery), try line("waist", coach.waist), try line("photos", coach.photos),
            try line("phaseReviews", coach.phaseReviews), try line("calendarMappings", coach.calendarMappings)
        ]
    }

    @MainActor static func digests(at store: URL) throws -> [String] { try digests(DataBackupService.capture(context: ModelContext(try open(store)))) }

    // MARK: Measuring

    static func footprint() -> Double {
        var info = task_vm_info_data_t(), size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    nonisolated(unsafe) static var sampling = false
    nonisolated(unsafe) static var peak = 0.0

    @MainActor static func measured(_ name: String, _ body: () async throws -> String) async {
        let base = footprint(); peak = base; sampling = true
        let sampler = Thread { while sampling { peak = max(peak, footprint()); usleep(1_000) } }
        sampler.start()
        let start = Date()
        var note: String
        do { note = try await body() } catch { note = "error=\(error.localizedDescription)" }
        let seconds = Date().timeIntervalSince(start)
        sampling = false
        print(String(format: "%@ seconds=%.2f addedMB=%.0f %@", name, seconds, peak - base, note))
    }

    static func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1 }

    @MainActor static func exportFile(from store: URL, to destination: URL) async {
        guard let container = try? open(store) else { print("FAILED: open"); exit(1) }
        await measured("export") {
            let archive = try await DataBackupService.exportAll(context: container.mainContext)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: archive, to: destination)
            return "bytes=\(size(destination))"
        }
        print("leftovers=\(leftovers().count)")
    }

    @MainActor static func importFile(_ archive: URL, into store: URL) async {
        guard let container = try? open(store) else { print("FAILED: open"); exit(1) }
        await measured("import") {
            try await DataBackupService.import(from: archive, context: container.mainContext)
            return "ok"
        }
        print("leftovers=\(leftovers().count) runs=\((try? ModelContext(container).fetchCount(FetchDescriptor<RunningSession>())) ?? -1)")
    }

    /// Temporary backup files and unfinished restores that should be gone.
    static func leftovers() -> [String] {
        let files = FileManager.default
        return ((try? files.contentsOfDirectory(atPath: temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("Pace&Plates-Backup-") }
            + ((try? files.contentsOfDirectory(atPath: CoachHistoryArchive.restoreDirectory.path)) ?? [])
    }
}

#if !EARLIER
extension BackupSizeChecks {
    static var sorted: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return encoder }
    static func whole(_ file: BackupFile) throws -> Data { try sorted.encode(file) }
    static func streamed(_ file: BackupFile) throws -> Data { var data = Data(); try file.writeRecords { data.append($0) }; return data }
    static func read(_ json: Data, piece: Int = 1 << 20) throws -> BackupFile {
        var position = json.startIndex
        return try BackupFile.readRecords {
            guard position < json.endIndex else { return nil }
            defer { position = min(position + piece, json.endIndex) }
            return json[position..<min(position + piece, json.endIndex)]
        }
    }
    static func folder(_ name: String) -> URL { CoachPersistence.directory.deletingLastPathComponent().appendingPathComponent("checks/\(name)") }
    @MainActor static func store(_ name: String) throws -> ModelContainer { try open(folder(name).appendingPathComponent("default.store")) }
    @MainActor static func checkRestore(of archive: URL, into name: String, gives file: BackupFile, _ message: String) async throws {
        let container = try store(name)
        try await DataBackupService.import(from: archive, context: container.mainContext)
        check(try digests(DataBackupService.capture(context: ModelContext(container))) == digests(file), message)
    }

    @MainActor static func checks() async throws {
        let photo = try makePhoto()
        try CoachPhotoStore.finalize(photo)
        let small = try store("small"), context = ModelContext(small)
        context.autosaveEnabled = false
        try fill(context, Profile(), photo: photo)
        let file = try DataBackupService.capture(context: context)
        try addRepeatedRun(context)
        let repeated = try DataBackupService.capture(context: context)
        check(file.formatVersion == 5 && repeated.formatVersion == 6, "A repeated ID needs format 6")
        check(try digests(file).allSatisfy { !$0.contains(" 0 ") }, "The fixture fills every collection")

        try checkText(file, repeated)
        try checkDamagedText(file)
        let archive = try await checkArchives(file, repeated, photo)
        try checkHostileFiles(archive, file)
        try await checkLongRoutes()
        try await checkOlderFormats(file)
        try await checkInterruptions(archive, file)
        try await checkEdgeOfOldLimit()
        check(leftovers().isEmpty, "Nothing is left behind: \(leftovers())")
        print("Backup size: \(count) checks passed")
    }

    // MARK: Same JSON as before

    @MainActor static func checkText(_ file: BackupFile, _ repeated: BackupFile) throws {
        var empty = file
        empty.exerciseLogs = []; empty.runningSessions = []
        for (name, value) in [("format 5", file), ("format 6", repeated), ("no sets or runs", empty)] {
            let expected = try whole(value)
            check(try streamed(value) == expected, "\(name): the written records are byte for byte what one encoder gives")
            let shuffled = JSONEncoder(), pretty = JSONEncoder()
            pretty.outputFormatting = [.prettyPrinted]
            for (style, json) in [("sorted", expected), ("unsorted with escaped slashes", try shuffled.encode(value)), ("indented", try pretty.encode(value))] {
                for piece in [1, 2, 3, 7, 1_000, 1 << 20] {
                    check(try whole(read(json, piece: piece)) == expected, "\(name), \(style), \(piece)-byte pieces")
                }
            }
        }
    }

    /// The reader must accept, refuse and understand the same text as JSONDecoder.
    @MainActor static func checkDamagedText(_ file: BackupFile) throws {
        var brief = file
        brief.exerciseLogs = Array(file.exerciseLogs.prefix(2)); brief.runningSessions = Array(file.runningSessions.prefix(2)); brief.aiConversations = []
        for index in brief.runningSessions.indices { brief.runningSessions[index].locations = Data("route".utf8) }
        let json = try whole(brief), marks = Array(#"[]{},:"\ 0n"#.utf8)
        let places = json.indices.filter { marks.contains(json[$0]) }
        var random = RNG(state: 11), accepted = 0
        for n in 0..<6_000 {
            var text = json
            for _ in 0...(n % 2) {
                let place = n % 3 == 0 ? Int.random(in: 0..<text.count, using: &random) : min(places.randomElement(using: &random)!, text.count - 1)
                switch n % 5 {
                case 0: text.remove(at: place)
                case 1: text.insert(marks.randomElement(using: &random)!, at: place)
                case 2: text[place] = marks.randomElement(using: &random)!
                case 3: text = Data(text.prefix(place + 1))
                default: let end = min(place + Int.random(in: 1...40, using: &random), text.count); text.insert(contentsOf: Data(text[place..<end]), at: place)
                }
            }
            let expected = (try? JSONDecoder().decode(BackupFile.self, from: text)).flatMap { try? whole($0) }
            let actual = (try? read(text, piece: 1 + n % 97)).flatMap { try? whole($0) }
            if expected != nil { accepted += 1 }
            check(actual == expected, "Damaged text \(n) is \(expected == nil ? "refused" : "read") like JSONDecoder: \(String(decoding: text, as: UTF8.self))")
        }
        check(accepted > 100 && accepted < 5_000, "Damaged text covers both outcomes (\(accepted) accepted)")
        // Every way rows can be separated, which random damage rarely reaches.
        let row = String(decoding: try sorted.encode(brief.exerciseLogs[0]), as: UTF8.self)
        let all = String(decoding: try whole(BackupFile(exportedAt: day, exerciseDefinitions: [], workoutSessions: [], exerciseLogs: [], runningSessions: [], weightEntries: [])), as: UTF8.self)
        for rows in ["[]", "[ \n\t]", "[,]", "[R]", "[ R , R ]", "[R,]", "[R, ]", "[,R]", "[R,,R]", "[R R]", "[R]]", "[R}", "[R", "[[R]]", "[null]", "[1]", "{}", "null", "[R],\"exerciseLogs2\":[R]"] {
            let text = Data(all.replacingOccurrences(of: #""exerciseLogs":[]"#, with: #""exerciseLogs":"# + rows.replacingOccurrences(of: "R", with: row)).utf8)
            let expected = (try? JSONDecoder().decode(BackupFile.self, from: text)).flatMap { try? whole($0) }
            check((try? read(text, piece: 5)).flatMap { try? whole($0) } == expected, "Rows written as \(rows) are treated as JSONDecoder treats them")
        }
        let twice = String(decoding: json, as: UTF8.self).replacingOccurrences(of: #""exportedAt""#, with: #""exerciseLogs":[],"exportedAt""#)
        rejects("a repeated collection") { _ = try read(Data(twice.utf8)) }
    }

    // MARK: Archives

    @MainActor static func makePhoto() throws -> CoachPreparedPhoto {
        var random = RNG(state: 3)
        let pixels = route(256 * 256 * 4, &random)
        let image = CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1_024, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: pixels as CFData)!,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let data = NSMutableData(), destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return try CoachPhotoStore.prepare(data: data as Data, id: id(99, 1))
    }

    /// The layout released versions write: no padding after the manifest.
    static func releasedArchive(_ records: Data, version: Int = 5, bytes: Int? = nil, digest: String? = nil, length: UInt64? = nil,
                                assets: [CoachHistoryArchive.Entry] = [], photos: Data = Data()) throws -> Data {
        let manifest = try sorted.encode(CoachHistoryArchive.Manifest(format: "pace-and-plates.history", version: version, photosIncluded: !assets.isEmpty,
            records: .init(path: "records.json", bytes: bytes ?? records.count, digest: digest ?? CoachPhotoStore.digest(records)), assets: assets))
        var data = version == 6 ? CoachHistoryArchive.physicalMagic : CoachHistoryArchive.magic
        withUnsafeBytes(of: (length ?? UInt64(manifest.count)).bigEndian) { data.append(contentsOf: $0) }
        return data + manifest + records + photos
    }

    @MainActor static func checkArchives(_ file: BackupFile, _ repeated: BackupFile, _ photo: CoachPreparedPhoto) async throws -> Data {
        let photoURL = try CoachPhotoStore.assetURL(for: photo.assetKey), jpeg = try Data(contentsOf: photoURL)
        let exported = try CoachHistoryArchive.export(file, includePhotos: true)
        defer { try? FileManager.default.removeItem(at: exported) }
        let archive = try Data(contentsOf: exported)
        let length = Int(archive[11..<19].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        let manifest = try JSONDecoder().decode(CoachHistoryArchive.Manifest.self, from: archive[19..<19 + length])
        check(archive[(19 + length)...] == (try whole(file)) + jpeg && manifest.photosIncluded, "The archive holds the usual records and the photo")
        try FileManager.default.removeItem(at: photoURL)
        try await checkRestore(of: exported, into: "photo", gives: file, "Every collection is restored")
        check(try Data(contentsOf: photoURL) == jpeg, "The photo is restored")

        let entry = manifest.assets
        for (name, value, version) in [("5", file, 5), ("6", repeated, 6)] {
            let released = folder("released-\(name).pacebackup")
            try releasedArchive(whole(value), version: version, assets: entry, photos: jpeg).write(to: released)
            try await checkRestore(of: released, into: "released-\(name)", gives: value, "A released version \(name) archive is restored")
        }
        let physical = try CoachHistoryArchive.export(repeated, includePhotos: true)
        defer { try? FileManager.default.removeItem(at: physical) }
        try await checkRestore(of: physical, into: "physical", gives: repeated, "Repeated IDs survive")
        try await checkRestore(of: physical, into: "physical", gives: repeated, "Repeated IDs survive a second restore")
        let copy = try DataBackupService.capture(context: ModelContext(try store("physical")))
        check(try repeated.physicalRecords!.hasSameContent(as: copy.physicalRecords!, file: repeated, otherFile: copy), "Physical relationships survive")
        let order = repeated.physicalRecords!.rows.map(\.collection).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        check(order.prefix(5) == ["exerciseDefinitions", "workoutSessions", "exerciseLogs", "runningSessions", "weightEntries"] && Set(order).count == order.count, "Physical rows keep their usual order")
        var changed = repeated
        changed.runningSessions[changed.runningSessions.firstIndex { $0.id == id(4, 0) }!].locations.append(1)
        let conflicting = try CoachHistoryArchive.export(changed, includePhotos: true)
        defer { try? FileManager.default.removeItem(at: conflicting) }
        let existing = try store("physical")
        var refusal = ""
        do { try await DataBackupService.import(from: conflicting, context: existing.mainContext) } catch { refusal = error.localizedDescription }
        check(refusal.contains("differs from this backup"), "Repeated IDs with other content are not merged: \(refusal)")
        check(try digests(DataBackupService.capture(context: ModelContext(existing))) == digests(repeated), "A refused restore changes nothing")
        var otherRoute = copy
        otherRoute.runningSessions[0].locations.append(1)
        check(try !repeated.physicalRecords!.hasSameContent(as: copy.physicalRecords!, file: repeated, otherFile: otherRoute), "A changed route is still a difference")

        for (name, damage) in [("missing", { try FileManager.default.removeItem(at: photoURL) }), ("damaged", { try (Data([0]) + jpeg.dropFirst()).write(to: photoURL) }),
                               ("cut short", { try jpeg.dropLast().write(to: photoURL) })] as [(String, () throws -> Void)] {
            try damage()
            rejects("a \(name) photo", containing: name == "missing" ? "" : "missing or damaged") { _ = try CoachHistoryArchive.export(file, includePhotos: true) }
            check(leftovers().filter { ![exported, physical, conflicting].map(\.lastPathComponent).contains($0) }.isEmpty, "A \(name) photo leaves no file")
            try jpeg.write(to: photoURL)
        }
        let withoutPhotos = try await DataBackupService.exportAll(context: ModelContext(try store("photo")), includePhotos: false)
        check(try CoachHistoryArchive.prepareImport(from: withoutPhotos).file.coach?.photos.isEmpty == true, "Photos can be left out")
        try FileManager.default.removeItem(at: withoutPhotos)
        try? FileManager.default.removeItem(at: CoachHistoryArchive.restoreDirectory)
        return archive
    }

    @MainActor static func checkHostileFiles(_ archive: Data, _ file: BackupFile) throws {
        let target = folder("hostile.pacebackup")
        func refuses(_ name: String, _ data: Data, containing text: String = "") throws {
            try data.write(to: target)
            rejects(name, containing: text) { _ = try CoachHistoryArchive.prepareImport(from: target) }
            check(leftovers().isEmpty, "\(name) leaves nothing staged")
        }
        for position in stride(from: 0, to: archive.count, by: max(1, archive.count / 250)) + Array(0..<40) {
            var damaged = archive; damaged[position] ^= 1
            try refuses("a changed byte at \(position)", damaged)
            try refuses("a file cut at \(position)", archive.prefix(position))
        }
        try refuses("a file missing its last byte", archive.dropLast())
        try refuses("one extra byte", archive + [0], containing: "trailing")
        try refuses("a second archive on the end", archive + archive, containing: "trailing")
        var plain = file; plain.coach?.photos = []
        let records = try whole(plain)
        try refuses("a wrong digest", releasedArchive(records, digest: String(repeating: "a", count: 64)), containing: "digest")
        try refuses("plain JSON that names photos", whole(file), containing: "image assets")
        for bytes in [0, -1, records.count - 1, records.count + 1, CoachHistoryArchive.maxRecords + 1, Int.max] { try refuses("a \(bytes)-byte record claim", releasedArchive(records, bytes: bytes)) }
        for length in [0, UInt64(CoachHistoryArchive.maxManifest) + 1, UInt64(Int.max), .max] { try refuses("a \(length)-byte manifest claim", releasedArchive(records, length: length), containing: "manifest size") }
        let digest = String(repeating: "a", count: 64)
        let many = (0..<100).map { CoachHistoryArchive.Entry(path: "photos/\(id(98, $0).uuidString).jpg", bytes: CoachHistoryArchive.maxAsset, digest: digest) }
        try refuses("more than 2 GiB of photos", releasedArchive(records, assets: many), containing: "2 GiB")
        try refuses("an unsafe path", releasedArchive(records, assets: [.init(path: "photos/../x.jpg", bytes: 1, digest: digest)]), containing: "Unsafe")
        try FileManager.default.removeItem(at: target)

        // Memory use is what the smaller limit protects, so feed these from memory instead of a file.
        let blank = Data(repeating: 0x20, count: 1 << 20)
        func flood(_ start: Data, _ filler: Data) throws { var n = -1; _ = try BackupFile.readRecords { n += 1; return n == 0 ? start : n > 80 ? nil : filler } }
        rejects("more than 64 MiB besides routes", containing: "without routes") { try flood(records, blank) }
        rejects("one endless run", containing: "without routes") { try flood(Data(#"{"runningSessions":[{"locations":""#.utf8), Data(repeating: 0x41, count: 1 << 20)) }
        rejects("an unfinished collection", containing: "Truncated") { _ = try read(Data(#"{"exerciseLogs":["#.utf8)) }
        var wordy = plain
        wordy.aiConversations![0] = .init(id: id(8, 0), date: day, mode: "", goal: "", prompt: "", response: String(repeating: "x", count: 65 << 20), model: "", structuredPlanJSON: nil)
        rejects("a backup that import would refuse", containing: "without routes") { _ = try CoachHistoryArchive.export(wordy, includePhotos: false) }
        check(leftovers().isEmpty, "A refused export leaves no file")
    }

    // MARK: Routes on disk, cancelling and full disks

    static func partialExport() -> Int { leftovers().filter { $0.hasSuffix(".pacebackup") }.map { size(temporaryDirectory.appendingPathComponent($0)) }.max() ?? 0 }

    /// Also returns the largest size the file reached.
    @MainActor static func whenPartlyWritten(_ context: ModelContext, _ action: (Task<URL, Error>) -> Void) async -> (error: Error?, bytes: Int) {
        let export = Task { try await DataBackupService.exportAll(context: context) }
        while partialExport() < 2 << 20 { try? await Task.sleep(for: .microseconds(200)) }
        action(export)
        let largest = Task.detached { var most = 0; while !Task.isCancelled { most = max(most, partialExport()); usleep(200) }; return most }
        defer { largest.cancel() }
        do { try FileManager.default.removeItem(at: await export.value); return (nil, 0) } catch { largest.cancel(); return (error, await largest.value) }
    }

    static func limitingFileSize<T>(to bytes: Int, _ body: () throws -> T) rethrows -> T {
        signal(SIGXFSZ, SIG_IGN) // Writes past the limit then fail as they would on a full disk.
        var limit = rlimit(); getrlimit(RLIMIT_FSIZE, &limit)
        let original = limit
        limit.rlim_cur = rlim_t(bytes); setrlimit(RLIMIT_FSIZE, &limit)
        defer { var original = original; setrlimit(RLIMIT_FSIZE, &original) }
        return try body()
    }

    @MainActor static func checkLongRoutes() async throws {
        let container = try store("routes"), context = ModelContext(container)
        context.autosaveEnabled = false
        try fill(context, Profile(runs: 420, routeBytes: 100_000))
        let models = BackupPhysicalGraph.sorted(try context.fetch(FetchDescriptor<RunningSession>()))
        func matches(_ file: BackupFile) -> Bool {
            file.runningSessions.count == models.count && zip(file.runningSessions, models).allSatisfy { $0.id == $1.id && $0.locations == $1.locations && $0.date == $1.date && $0.notes == $1.notes }
        }
        let file = try DataBackupService.capture(context: ModelContext(container))
        check(matches(file), "Runs read in batches keep their order and routes")
        check(leftovers().isEmpty, "Routes moved to disk have no visible file")
        check(matches(limitingFileSize(to: 1 << 20) { try! DataBackupService.capture(context: ModelContext(container)) }), "Without scratch space the routes stay in memory")

        let unsaved = ModelContext(container); unsaved.autosaveEnabled = false
        let edited = try unsaved.fetch(FetchDescriptor<RunningSession>()).first { $0.id == id(4, 5) }!
        edited.locations = Data("unsaved".utf8)
        unsaved.insert(RunningSession(id: id(4, 9_999), date: day, distance: 1, distanceUnit: "km", duration: 1, activityType: "running"))
        let seen = try DataBackupService.capture(context: unsaved).runningSessions
        check(seen.count == 421 && seen.first { $0.id == id(4, 5) }?.locations == Data("unsaved".utf8), "Unsaved edits are backed up")

        for limit in [0, 10, 1 << 20, 20 << 20] {
            rejects("a full disk after \(limit) bytes") { try limitingFileSize(to: limit) { _ = try CoachHistoryArchive.export(file, includePhotos: true) } }
            check(leftovers().isEmpty, "A full disk after \(limit) bytes leaves no file")
        }
        let cancelled = await whenPartlyWritten(ModelContext(container)) { $0.cancel() }
        check(cancelled.error is CancellationError && cancelled.bytes < 40 << 20 && leftovers().isEmpty, "Cancelling stops the export and removes its file")
        let purged = await whenPartlyWritten(ModelContext(container)) { _ in WearableWorkoutInboxService.prepareForLocalDataPurge(); DataBackupService.removeStaleExportFiles() }
        check(purged.error != nil && leftovers().isEmpty, "Deleting all data during an export leaves no backup")

        let archive = try await DataBackupService.exportAll(context: ModelContext(container))
        for limit in [0, 1 << 20, 20 << 20] {
            rejects("a full disk while restoring after \(limit) bytes") { try limitingFileSize(to: limit) { _ = try CoachHistoryArchive.prepareImport(from: archive) } }
            check(leftovers() == [archive.lastPathComponent], "A restore that runs out of space leaves nothing staged")
        }
        try await checkRestore(of: archive, into: "routes-copy", gives: file, "Long routes are restored")
        try FileManager.default.removeItem(at: archive)
    }

    // MARK: Older files

    @MainActor static func checkOlderFormats(_ file: BackupFile) async throws {
        let inV4 = ["metricSourceHealthWorkoutUUID", "linkedHealthWorkoutUUIDsRaw", "healthMetricSourceName"]
        let inV5 = ["canonicalPlannedSessionID", "coachExecutionID", "executionStatusRaw", "hasMeasuredDistance", "intervalResultsData", "actualWeight", "performedExerciseKey", "completionProvenance", "endedAt"]
        let inV3 = ["exerciseOrder", "exerciseType", "isCompleted", "isIsolated", "shouldSaveAsTemplate", "isSampleData", "avgHeartRate", "maxHeartRate", "notes"]
        for version in 1...5 {
            var object = try JSONSerialization.jsonObject(with: whole(file)) as! [String: Any]
            object["formatVersion"] = version == 1 ? nil : version
            if version < 5 { object["coach"] = nil } else { var coach = object["coach"] as! [String: Any]; coach["photos"] = [Any](); object["coach"] = coach }
            if version < 4 { object["healthWorkoutInboxItems"] = nil; object["cardioWorkoutInboxItems"] = nil }
            let missing = (version < 5 ? inV5 : []) + (version < 4 ? inV4 : []) + (version < 3 ? inV3 : [])
            for name in ["workoutSessions", "exerciseLogs", "runningSessions"] {
                object[name] = (object[name] as! [[String: Any]]).map { $0.filter { !missing.contains($0.key) } }
            }
            let source = folder("v\(version).json")
            try JSONSerialization.data(withJSONObject: object, options: version % 2 == 0 ? [.prettyPrinted] : []).write(to: source)
            let expected = try JSONDecoder().decode(BackupFile.self, from: Data(contentsOf: source))
            check(try whole(CoachHistoryArchive.prepareImport(from: source).file) == whole(expected), "Version \(version) JSON is read in full")
            let container = try store("v\(version)")
            try await DataBackupService.import(from: source, context: container.mainContext)
            let copy = try DataBackupService.capture(context: ModelContext(container))
            check(Set(copy.runningSessions.map(\.locations)) == Set(file.runningSessions.map(\.locations)) && copy.exerciseLogs.count == file.exerciseLogs.count
                && copy.workoutSessions.count == file.workoutSessions.count && copy.weightEntries.count == file.weightEntries.count, "Version \(version) JSON is restored")
        }
    }

    // MARK: Interrupted restores

    @MainActor static func checkInterruptions(_ archive: Data, _ file: BackupFile) async throws {
        let source = folder("interrupted.pacebackup"), container = try store("interrupted"), context = container.mainContext
        try archive.write(to: source)
        func runs() throws -> Int { try ModelContext(container).fetchCount(FetchDescriptor<RunningSession>()) }
        _ = try CoachHistoryArchive.prepareImport(from: source)
        let pending = try CoachHistoryArchive.pendingRestores()
        check(try pending.count == 1 && pending[0].rollbackOnly && digests(pending[0].file) == digests(file), "An interrupted restore is found again")
        try await DataBackupService.resumePendingRestores(context: context)
        check(try leftovers().isEmpty && runs() == 0, "After a relaunch it is undone")

        let unfinished = CoachHistoryArchive.restoreDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: unfinished.appendingPathComponent("records.json"))
        try await DataBackupService.resumePendingRestores(context: context)
        check(try leftovers().isEmpty && runs() == 0, "A half-copied restore is removed")

        var staged = try CoachHistoryArchive.prepareImport(from: source).directory!
        let records = staged.appendingPathComponent("records.json"), original = try Data(contentsOf: records)
        for damaged in [original.dropLast(), original + [0x20], Data([0x20]) + original.dropFirst()] {
            try damaged.write(to: records)
            rejects("damaged staged records", containing: "damaged") { _ = try CoachHistoryArchive.pendingRestores() }
        }
        try FileManager.default.removeItem(at: staged)

        // Earlier versions could leave a restore that should be finished instead.
        staged = try CoachHistoryArchive.prepareImport(from: source).directory!
        let journal = staged.appendingPathComponent("journal.json")
        try Data(String(decoding: Data(contentsOf: journal), as: UTF8.self).replacingOccurrences(of: "rollback", with: "validated").utf8).write(to: journal)
        try await DataBackupService.resumePendingRestores(context: context)
        check(try leftovers().isEmpty && digests(DataBackupService.capture(context: ModelContext(container))) == digests(file), "A validated restore is finished after a relaunch")
    }

    // MARK: Around the old limit

    /// Records of exactly 64 MiB plus `extra` bytes, nearly all of them routes.
    static func edgeFile(extra: Int) throws -> BackupFile {
        var random = RNG(state: 5)
        func file(padding: Int) throws -> BackupFile {
            let object: [String: Any] = ["formatVersion": 5, "exportedAt": 0, "exerciseDefinitions": [], "workoutSessions": [], "exerciseLogs": [], "runningSessions": [], "weightEntries": [],
                "coach": try JSONSerialization.jsonObject(with: JSONEncoder().encode(CoachBackupGraph())),
                "aiConversations": [["id": id(8, 1).uuidString, "date": 0, "mode": "", "goal": "", "prompt": String(repeating: "p", count: padding), "response": "", "model": ""]]]
            return try JSONDecoder().decode(BackupFile.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let base = #"{"id":"%@","date":0,"distance":5,"distanceUnit":"km","duration":1500,"locations":"","activityType":"running"}"#
        let runs = try (0..<49).map { n in
            var run = try JSONDecoder().decode(BackupFile.RunningSessionDTO.self, from: Data(base.replacingOccurrences(of: "%@", with: id(4, n).uuidString).utf8))
            run.locations = route(1_020_000, &random)
            return run
        }
        var result = try file(padding: 0); result.runningSessions = runs
        var bytes = 0
        try result.writeRecords { bytes += $0.count }
        result = try file(padding: 64 << 20 + extra - bytes); result.runningSessions = runs
        return result
    }

    static func writeEdgeFile(extra: Int, to destination: URL) throws {
        let archive = try CoachHistoryArchive.export(edgeFile(extra: extra), includePhotos: false)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: archive, to: destination)
    }

    @MainActor static func checkEdgeOfOldLimit() async throws {
        for extra in [0, 1] {
            let file = try edgeFile(extra: extra), archive = folder("edge.pacebackup")
            try writeEdgeFile(extra: extra, to: archive)
            let restored = try CoachHistoryArchive.prepareImport(from: archive)
            check(restored.manifest?.records.bytes == 64 << 20 + extra, "The records are 64 MiB plus \(extra)")
            check(try digests(restored.file) == digests(file), "Records of 64 MiB plus \(extra) are read in full")
            restored.discard()
            try FileManager.default.removeItem(at: archive)
        }
    }
}
#endif
