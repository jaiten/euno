import HealthKit
import SwiftUI

/// Apple Health, both ways and each only when you turn it on: check-ins saved as State of Mind, and your days' sleep,
/// exercise and the like read, so Afterword can see what goes with how you feel.
@MainActor
final class HealthSync: ObservableObject {
    static let shared = HealthSync()
    private let store = HKHealthStore()

    @Published var enabled = UserDefaults.standard.bool(forKey: "healthSync") {
        didSet { UserDefaults.standard.set(enabled, forKey: "healthSync") }
    }
    @Published private(set) var lastError: String?

    // MARK: Reading

    @Published private(set) var reads = UserDefaults.standard.bool(forKey: "healthRead")
    /// Daily totals by day. Kept on this iPhone so they're there while it's locked; never backed up or put in iCloud.
    @Published private(set) var days: [Date: HealthDay] = [:]
    @Published private(set) var reading = false
    private var readAt: Date?
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Afterword/health.json")
    }
    static let window: TimeInterval = 366 * 86_400

    private init() {
        guard reads, let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([HealthDay].self, from: data) else { return }
        days = Dictionary(saved.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func turnOnReading() async {
        guard HKHealthStore.isHealthDataAvailable() else { lastError = "Apple Health isn't available here."; return }
        do {
            try await store.requestAuthorization(toShare: [], read: HealthReader.types)
            reads = true; UserDefaults.standard.set(true, forKey: "healthRead")
            await read(force: true)
        } catch { lastError = error.localizedDescription }
    }

    /// Stops reading and forgets what was read.
    func turnOffReading() {
        reads = false; UserDefaults.standard.set(false, forKey: "healthRead")
        days = [:]; readAt = nil; lastError = nil
        try? FileManager.default.removeItem(at: Self.file)
    }

    /// At most once an hour. Health can't be read while the phone is locked, so what was read before stays.
    func read(force: Bool = false) async {
        guard reads, !reading, force || readAt.map({ Date().timeIntervalSince($0) > 3_600 }) ?? true else { return }
        reading = true
        defer { reading = false }
        do {
            let found = try await HealthReader(store: store).days(from: Date().addingTimeInterval(-Self.window))
            guard reads else { return }
            days = found; readAt = Date(); lastError = nil
            var file = Self.file
            try JSONEncoder().encode(Array(found.values)).write(to: file, options: LibraryStore.keepSafely)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try file.setResourceValues(values)
        } catch { if days.isEmpty { lastError = error.localizedDescription } }
    }

    /// Days in a stretch of time, oldest first, a line each.
    func lines(from start: Date, to end: Date, limit: Int = 31) -> [String] {
        days.values.filter { $0.date >= Calendar.current.startOfDay(for: start) && $0.date < end }
            .sorted { $0.date < $1.date }.suffix(limit).map(\.line)
    }

    // MARK: Saving check-ins

    /// State of Mind needs iOS 18.
    var available: Bool {
        guard #available(iOS 18.0, *) else { return false }
        return HKHealthStore.isHealthDataAvailable()
    }

    /// Asks for permission to write State of Mind. Returns whether Afterword may write it.
    func turnOn() async -> Bool {
        guard available, #available(iOS 18.0, *) else { lastError = "Saving to Apple Health needs iOS 18."; return false }
        do {
            try await store.requestAuthorization(toShare: [HKSampleType.stateOfMindType()], read: [])
            let allowed = store.authorizationStatus(for: HKSampleType.stateOfMindType()) == .sharingAuthorized
            enabled = allowed
            lastError = allowed ? nil : "Allow Afterword in Health › Sharing › Apps to save check-ins."
            return allowed
        } catch { lastError = error.localizedDescription; enabled = false; return false }
    }

    /// Saves (or re-saves) one check-in. Quietly does nothing when off.
    func save(_ checkIn: CheckIn) async {
        guard enabled, available, #available(iOS 18.0, *), let sample = StateOfMind.sample(for: checkIn) else { return }
        do {
            try await deleteSaved(checkIn.id)
            try await store.save(sample)
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }

    func remove(_ id: UUID) async {
        guard enabled, available, #available(iOS 18.0, *) else { return }
        try? await deleteSaved(id)
    }

    /// Sends every past check-in. Returns how many were saved.
    func saveAll(_ checkIns: [CheckIn]) async -> Int {
        var saved = 0
        for checkIn in checkIns where HealthSync.valence(for: checkIn) != nil {
            await save(checkIn); if lastError == nil { saved += 1 }
        }
        return saved
    }

    @available(iOS 18.0, *)
    private func deleteSaved(_ id: UUID) async throws {
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HealthSync.idKey, allowedValues: [id.uuidString])
        _ = try? await store.deleteObjects(of: HKSampleType.stateOfMindType(), predicate: predicate)
    }

    nonisolated static let idKey = "AfterwordCheckIn"

    /// −1 (very unpleasant) to 1 (very pleasant).
    nonisolated static func valence(for checkIn: CheckIn) -> Double? {
        let words = checkIn.emotions ?? []
        let areas = words.compactMap { FeelingColor.area(of: $0) } + (words.isEmpty ? [checkIn.area].compactMap { $0 } : [])
        guard !areas.isEmpty else { return nil }
        let sign = areas.map { $0 == .highPleasant || $0 == .lowPleasant ? 1.0 : -1.0 }.reduce(0, +) / Double(areas.count)
        let strength = [0.35, 0.65, 0.95][max(0, min(2, (checkIn.intensity ?? 2) - 1))]
        return max(-1, min(1, sign * strength))
    }
}

@available(iOS 18.0, *)
enum StateOfMind {
    /// A check-in as a State of Mind: how pleasant (from the mood grid and how strongly), the words, and what it was about.
    static func sample(for checkIn: CheckIn) -> HKStateOfMind? {
        guard let valence = HealthSync.valence(for: checkIn) else { return nil }
        let labels = (checkIn.emotions ?? []).compactMap { labelMap[$0.lowercased()] }
        let associations = Array(Set(((checkIn.doing ?? []) + (checkIn.with ?? [])).compactMap { associationMap[$0] }))
        return HKStateOfMind(date: checkIn.date, kind: .momentaryEmotion, valence: valence,
                             labels: Array(labels.prefix(4)), associations: associations,
                             metadata: [HealthSync.idKey: checkIn.id.uuidString])
    }

    static let labelMap: [String: HKStateOfMind.Label] = [
        "amazed": .amazed, "angry": .angry, "annoyed": .annoyed, "anxious": .anxious, "ashamed": .ashamed,
        "calm": .calm, "confident": .confident, "content": .content, "disappointed": .disappointed,
        "discouraged": .discouraged, "drained": .drained, "excited": .excited, "frustrated": .frustrated,
        "grateful": .grateful, "guilty": .guilty, "happy": .happy, "hopeless": .hopeless, "hopeful": .hopeful,
        "irritated": .irritated, "jealous": .jealous, "joyful": .joyful, "lonely": .lonely, "peaceful": .peaceful,
        "proud": .proud, "relieved": .relieved, "sad": .sad, "satisfied": .satisfied, "scared": .scared,
        "stressed": .stressed, "surprised": .surprised, "worried": .worried, "overwhelmed": .overwhelmed,
        "relaxed": .calm, "at ease": .peaceful, "nervous": .anxious, "panicked": .scared, "tense": .stressed,
        "pressured": .stressed, "energized": .excited, "motivated": .confident, "inspired": .excited,
        "down": .sad, "hurt": .sad, "empty": .indifferent, "numb": .indifferent, "bored": .indifferent,
        "loved": .content, "safe": .content, "secure": .content, "balanced": .content, "rested": .content,
    ]

    static let associationMap: [String: HKStateOfMind.Association] = [
        "Working": .work, "Studying": .education, "Resting": .selfCare, "Exercising": .fitness, "Commuting": .travel,
        "Socializing": .friends, "Hobbies": .hobbies, "Chores": .tasks, "Family time": .family,
        "Partner": .partner, "Friends": .friends, "Family": .family, "Coworkers": .work, "Classmates": .education,
    ]
}
