import Charts
import SwiftUI
import UserNotifications

/// A quick daily check-in: a mood and a few 1–5 ratings, no recording needed.
struct CheckIn: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var mood: Mood = .unassigned
    /// Ratings from 1 to 5, keyed by `CheckIn.Measure`. Missing means skipped.
    var ratings: [Measure: Int] = [:]
    var note = ""
    /// Where on the mood grid they placed themselves, and the words they picked from it (newer check-ins).
    var area: FeelingArea? = nil
    var emotions: [String]? = nil
    /// What they were doing and who they were with.
    var doing: [String]? = nil
    var with: [String]? = nil
    /// How strongly they felt it: 1 a little, 2 quite, 3 very. Nil if they skipped it.
    var intensity: Int? = nil

    static let intensityWords = ["a little", "quite", "very"]
    var intensityWord: String? { intensity.map { CheckIn.intensityWords[max(0, min(2, $0 - 1))] } }

    /// Today's words, each in its own family's colour: "sad & calm" shows blue and green.
    var coloredFeelingText: Text? {
        guard let emotions, !emotions.isEmpty else { return feelingText.map { Text($0) } }
        return emotions.enumerated().reduce(Text("")) { text, item in
            let separator = item.offset == 0 ? "" : (item.offset == emotions.count - 1 ? " & " : ", ")
            return text + Text(separator).foregroundColor(Theme.ink3) + Text(item.element.lowercased()).foregroundColor(FeelingColor.textColor(for: item.element))
        }
    }

    enum Measure: String, Codable, CaseIterable, Identifiable, CodingKeyRepresentable {
        case energy, sleep, stress, connection
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var question: String {
            switch self {
            case .energy: "How's your energy?"
            case .sleep: "How did you sleep?"
            case .stress: "How stressed do you feel?"
            case .connection: "How connected do you feel to people?"
            }
        }
        /// Words for 1 and 5.
        var ends: (low: String, high: String) {
            switch self {
            case .energy: ("Drained", "Energised")
            case .sleep: ("Badly", "Well")
            case .stress: ("Calm", "Overwhelmed")
            case .connection: ("Alone", "Connected")
            }
        }
        var symbol: String {
            switch self {
            case .energy: "bolt.fill"
            case .sleep: "moon.fill"
            case .stress: "waveform.path.ecg"
            case .connection: "person.2.fill"
            }
        }
        var color: Color {
            switch self {
            case .energy: Theme.Palette.gold
            case .sleep: Theme.Palette.dusk
            case .stress: Theme.Palette.brick
            case .connection: Theme.Palette.sage
            }
        }
        /// The readable shade of the same colour, for labels.
        var textColor: Color {
            switch self {
            case .energy: Theme.Palette.goldText
            case .sleep: Theme.Palette.duskText
            case .stress: Theme.Palette.brickText
            case .connection: Theme.Palette.sageText
            }
        }
        /// For stress a higher number is harder; everything else, higher is better.
        var higherIsBetter: Bool { self != .stress }
        /// Words for a rating, used in prompts and accessibility.
        func describe(_ value: Int) -> String {
            let words: [Measure: [String]] = [
                .energy: ["very low", "low", "okay", "good", "high"],
                .sleep: ["very badly", "badly", "okay", "well", "very well"],
                .stress: ["not at all", "a little", "somewhat", "very", "overwhelmed"],
                .connection: ["very alone", "a bit alone", "okay", "connected", "very connected"],
            ]
            return words[self]?[max(0, min(4, value - 1))] ?? "\(value)"
        }
    }

    var isEmpty: Bool {
        mood == .unassigned && ratings.isEmpty && (emotions ?? []).isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "proud & good", or the mood's name for older check-ins.
    var feelingText: String? {
        if let emotions, !emotions.isEmpty { return emotions.formatted(.list(type: .and)).replacingOccurrences(of: " and ", with: " & ") }
        return mood == .unassigned ? nil : mood.label.lowercased()
    }

    /// One line for the companion, e.g. "2 days ago: feeling calm; energy low, slept well. Note: tired after work".
    func line(relativeTo now: Date) -> String {
        let ago = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
        var parts: [String] = []
        if let emotions, !emotions.isEmpty {
            let families = Set(emotions.compactMap { FeelingColor.area(of: $0) })
            parts.append("feeling " + (intensityWord.map { "\($0) " } ?? "") + emotions.joined(separator: ", ")
                         + (families.count > 1 ? " (a mix)" : area.map { " (\($0.title.lowercased()))" } ?? ""))
        } else if mood != .unassigned { parts.append("feeling \(mood.rawValue)") }
        if let doing, !doing.isEmpty { parts.append("doing: \(doing.joined(separator: ", ").lowercased())") }
        if let with, !with.isEmpty { parts.append("with: \(with.joined(separator: ", ").lowercased())") }
        let rated = Measure.allCases.compactMap { m in ratings[m].map { "\(m.rawValue) \(m.describe($0))" } }
        if !rated.isEmpty { parts.append(rated.joined(separator: ", ")) }
        var text = "\(ago): " + (parts.isEmpty ? "checked in" : parts.joined(separator: "; "))
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { text += ". Note: \(trimmed.prefix(200))" }
        return text
    }
}

/// Pure check-in logic, kept separate so it can be tested.
/// The four corners of a mood grid: energy (high/low) by pleasantness. Each has its own words.
enum FeelingArea: String, Codable, CaseIterable, Identifiable {
    case highUnpleasant, highPleasant, lowUnpleasant, lowPleasant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .highUnpleasant: "High energy, unpleasant"
        case .highPleasant: "High energy, pleasant"
        case .lowUnpleasant: "Low energy, unpleasant"
        case .lowPleasant: "Low energy, pleasant"
        }
    }
    var color: Color {
        switch self {
        case .highUnpleasant: Theme.Palette.brick
        case .highPleasant: Theme.Palette.gold
        case .lowUnpleasant: Theme.Palette.dusk
        case .lowPleasant: Theme.Palette.sage
        }
    }
    /// The readable shade, for words and for white text on a filled chip.
    var textColor: Color {
        switch self {
        case .highUnpleasant: Theme.Palette.brickText
        case .highPleasant: Theme.Palette.goldText
        case .lowUnpleasant: Theme.Palette.duskText
        case .lowPleasant: Theme.Palette.sageText
        }
    }
    var words: [String] {
        switch self {
        case .highUnpleasant: ["stressed", "anxious", "overwhelmed", "frustrated", "angry", "nervous", "worried", "irritated",
                               "tense", "restless", "pressured", "scared", "annoyed", "jealous", "panicked"]
        case .highPleasant: ["happy", "excited", "proud", "energized", "hopeful", "motivated", "joyful", "confident",
                             "inspired", "playful", "focused", "optimistic", "amazed", "surprised", "loved"]
        case .lowUnpleasant: ["sad", "tired", "lonely", "drained", "down", "disappointed", "bored", "hurt",
                              "discouraged", "numb", "guilty", "empty", "ashamed", "homesick", "hopeless"]
        case .lowPleasant: ["calm", "content", "relaxed", "grateful", "peaceful", "relieved", "rested", "at ease",
                            "satisfied", "reflective", "safe", "balanced", "comfortable", "thoughtful", "secure"]
        }
    }
    /// The closest of Afterword's moods, so charts and filters keep working.
    func mood(for emotion: String?) -> Mood {
        switch self {
        case .highUnpleasant:
            return ["frustrated", "angry", "irritated", "annoyed", "jealous"].contains(emotion ?? "") ? .frustrated : .anxious
        case .highPleasant:
            return ["excited", "energized", "motivated", "inspired", "playful", "amazed", "surprised"].contains(emotion ?? "") ? .excited : .happy
        case .lowUnpleasant: return .sad
        case .lowPleasant: return .calm
        }
    }
    static let doing = ["Working", "Studying", "Resting", "Exercising", "Commuting", "Eating", "Socializing",
                        "Hobbies", "Outside", "Chores", "On my phone", "Family time"]
    static let with = ["Alone", "Partner", "Friends", "Family", "Coworkers", "Classmates", "Pet", "Strangers"]
}

enum CheckIns {
    static func today(_ checkIns: [CheckIn], now: Date = Date(), calendar: Calendar = .current) -> CheckIn? {
        checkIns.filter { calendar.isDate($0.date, inSameDayAs: now) }.max { $0.date < $1.date }
    }

    /// Days in a row, ending today or yesterday, with at least one check-in.
    static func streak(_ checkIns: [CheckIn], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = Set(checkIns.map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while days.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    struct Point: Identifiable { let date: Date; let measure: CheckIn.Measure; let value: Double; var id: String { "\(measure.rawValue)-\(date.timeIntervalSince1970)" } }

    /// Daily averages per measure over the last `days` days, for charting.
    static func points(_ checkIns: [CheckIn], days: Int = 30, now: Date = Date(), calendar: Calendar = .current) -> [Point] {
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: now)) ?? now
        var sums: [Date: [CheckIn.Measure: (total: Int, count: Int)]] = [:]
        for checkIn in checkIns where checkIn.date >= start && checkIn.date <= now {
            let day = calendar.startOfDay(for: checkIn.date)
            for (measure, value) in checkIn.ratings {
                let old = sums[day]?[measure] ?? (0, 0)
                sums[day, default: [:]][measure] = (old.total + value, old.count + 1)
            }
        }
        return sums.keys.sorted().flatMap { day in
            CheckIn.Measure.allCases.compactMap { m in
                sums[day]?[m].map { Point(date: day, measure: m, value: Double($0.total) / Double($0.count)) }
            }
        }
    }

    struct Change: Equatable { let measure: CheckIn.Measure; let before: Double; let now: Double }

    /// How each measure's average over the last `days` days compares with the `days` before.
    /// Only includes measures with at least two ratings in each period and a change of 0.5 or more.
    static func changes(_ checkIns: [CheckIn], days: Int = 14, now: Date = Date(), calendar: Calendar = .current) -> [Change] {
        let today = calendar.startOfDay(for: now)
        guard let recentStart = calendar.date(byAdding: .day, value: -(days - 1), to: today),
              let earlierStart = calendar.date(byAdding: .day, value: -days, to: recentStart) else { return [] }
        func average(_ m: CheckIn.Measure, from: Date, to: Date) -> Double? {
            let values = checkIns.filter { $0.date >= from && $0.date < to }.compactMap { $0.ratings[m] }
            return values.count >= 2 ? Double(values.reduce(0, +)) / Double(values.count) : nil
        }
        return CheckIn.Measure.allCases.compactMap { m in
            guard let before = average(m, from: earlierStart, to: recentStart),
                  let recent = average(m, from: recentStart, to: now.addingTimeInterval(1)),
                  abs(recent - before) >= 0.5 else { return nil }
            return Change(measure: m, before: before, now: recent)
        }
    }

    static func sentence(for change: Change) -> String {
        let up = change.now > change.before
        let better = up == change.measure.higherIsBetter
        let verb = up ? "up" : "down"
        return "\(change.measure.label) is \(verb) from \(change.before.formatted(.number.precision(.fractionLength(1)))) to \(change.now.formatted(.number.precision(.fractionLength(1))))" + (better ? "." : ", worth keeping an eye on.")
    }
}

/// The daily check-in reminder, a local notification only.
@MainActor final class CheckInReminder: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = CheckInReminder()
    nonisolated static let identifier = "daily-check-in"
    /// The daily voice check-in: tapping it opens Afterword already recording.
    nonisolated static let voiceIdentifier = "daily-voice-check-in"
    nonisolated static let category = "check-in"
    nonisolated static let recordAction = "record", checkInAction = "check-in"
    private let defaults = UserDefaults.standard

    @Published var enabled: Bool
    @Published var time: Date
    @Published var voiceEnabled: Bool
    @Published var voiceTime: Date
    /// Set when the person taps the reminder, so the app opens the check-in.
    @Published var openRequested = false
    /// Set when the person taps the voice reminder (or its Record button), so the app starts recording.
    @Published var recordRequested = false
    @Published var denied = false

    override init() {
        enabled = defaults.bool(forKey: "checkInReminder")
        time = Self.time(hour: defaults.object(forKey: "checkInHour") as? Int ?? 20, minute: defaults.object(forKey: "checkInMinute") as? Int ?? 0)
        voiceEnabled = defaults.bool(forKey: "voiceReminder")
        voiceTime = Self.time(hour: defaults.object(forKey: "voiceHour") as? Int ?? 21, minute: defaults.object(forKey: "voiceMinute") as? Int ?? 0)
        super.init()
    }

    private static func time(hour: Int, minute: Int) -> Date {
        var components = DateComponents(); components.hour = hour; components.minute = minute
        return Calendar.current.date(from: components) ?? Date()
    }

    func activate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Both reminders offer both ways to check in from the notification itself.
        let record = UNNotificationAction(identifier: Self.recordAction, title: "Record a Voice Note",
                                          options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "mic.fill"))
        let checkIn = UNNotificationAction(identifier: Self.checkInAction, title: "Quick Check-In",
                                           options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [record, checkIn], intentIdentifiers: [])])
    }

    /// The written check-in reminder.
    func update(enabled: Bool, time: Date) async {
        let on = await schedule(Self.identifier, enabled: enabled, time: time,
                                title: "How are you today?", body: "Take 30 seconds to check in.")
        self.enabled = on; self.time = time
        save(on, time, keys: ("checkInReminder", "checkInHour", "checkInMinute"))
    }

    /// The voice check-in reminder.
    func updateVoice(enabled: Bool, time: Date) async {
        let on = await schedule(Self.voiceIdentifier, enabled: enabled, time: time,
                                title: "How was today?", body: "Tap to talk it through for a minute. Afterword starts listening right away.")
        voiceEnabled = on; voiceTime = time
        save(on, time, keys: ("voiceReminder", "voiceHour", "voiceMinute"))
    }

    /// Schedules (or removes) one repeating daily notification; returns whether it is on.
    private func schedule(_ identifier: String, enabled: Bool, time: Date, title: String, body: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard enabled else { return false }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { denied = true; return false }
        denied = false
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.category
        let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.hour, .minute], from: time), repeats: true)
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        return true
    }

    private func save(_ on: Bool, _ time: Date, keys: (on: String, hour: String, minute: String)) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        defaults.set(on, forKey: keys.on)
        defaults.set(parts.hour, forKey: keys.hour); defaults.set(parts.minute, forKey: keys.minute)
    }

    /// What tapping a reminder (or one of its buttons) should open.
    nonisolated static func destination(identifier: String, action: String) -> (record: Bool, checkIn: Bool) {
        switch action {
        case recordAction: return (true, false)
        case checkInAction: return (false, true)
        case UNNotificationDefaultActionIdentifier:
            if identifier == voiceIdentifier { return (true, false) }
            if identifier == Self.identifier { return (false, true) }
            return (false, false)
        default: return (false, false)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = Self.destination(identifier: response.notification.request.identifier, action: response.actionIdentifier)
        await MainActor.run {
            if target.record { recordRequested = true }
            if target.checkIn { openRequested = true }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

// MARK: Views

/// A check-in in three steps: where you are on the mood grid, the words that fit, then what you're doing and who with.
struct CheckInView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var checkIn: CheckIn
    @State private var path: [Step] = []
    @State private var saved = false
    @State private var confirmDelete = false
    private let isNew: Bool

    enum Step: Hashable { case words, details }

    init(editing: CheckIn? = nil) {
        _checkIn = State(initialValue: editing ?? CheckIn())
        isNew = editing == nil
        if let editing, editing.area != nil { _path = State(initialValue: [.words, .details]) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            FeelingGrid(selection: checkIn.area) { area in
                if checkIn.area != area { checkIn.emotions = [] }
                checkIn.area = area
                path = [.words]
            }
            .navigationTitle(isNew ? "Check in" : checkIn.date.formatted(.dateTime.month().day().hour().minute()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if !isNew {
                    ToolbarItem(placement: .destructiveAction) {
                        Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete check-in")
                    }
                }
            }
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .words:
                    EmotionPicker(area: checkIn.area ?? .lowPleasant, selection: Binding(get: { checkIn.emotions ?? [] }, set: { checkIn.emotions = $0 }),
                                  intensity: $checkIn.intensity) {
                        path.append(.details)
                    }
                case .details:
                    CheckInDetails(checkIn: $checkIn) { complete() }
                }
            }
        }
        .sensoryFeedback(.success, trigger: saved)
        .confirmationDialog("Delete this check-in?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete check-in", role: .destructive) { library.deleteCheckIn(checkIn.id); dismiss() }
        } message: { Text("This can't be undone.") }
    }

    private func complete() {
        // The first word picked leads; its own family sets the mood used by charts and filters.
        if let first = checkIn.emotions?.first, let area = FeelingColor.area(of: first) { checkIn.mood = area.mood(for: first) }
        else if let area = checkIn.area { checkIn.mood = area.mood(for: checkIn.emotions?.first) }
        library.saveCheckIn(checkIn)
        saved = true
        dismiss()
    }
}

/// Four colour fields: energy runs top to bottom, pleasantness left to right.
struct FeelingGrid: View {
    var selection: FeelingArea?
    let choose: (FeelingArea) -> Void
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("How are you feeling right now?")
                .font(Theme.Fonts.title)
                .padding(.top, 12)
            Text("Start with the strongest feeling. You can add others next.")
                .font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
            Spacer(minLength: 16)
            VStack(spacing: 10) {
                Label("Higher energy", systemImage: "arrow.up").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(FeelingArea.allCases) { area in tile(area) }
                }
                Label("Lower energy", systemImage: "arrow.down").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                HStack {
                    Label("Unpleasant", systemImage: "arrow.left")
                    Spacer()
                    Label { Text("Pleasant") } icon: { Image(systemName: "arrow.right") }.labelStyle(TrailingIconLabel())
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
        }
        .padding(.horizontal, Theme.Space.margin)
        .afterwordStyle()
        .background { Backdrop() }
    }

    private func tile(_ area: FeelingArea) -> some View {
        // White on gold is hard to read; the bright tile gets dark ink instead.
        let ink: Color = area == .highPleasant ? Color(UIColor(hex: 0x2A1F1C)) : .white
        let words = area.words.prefix(3).map(\.localizedCapitalized)
        return Button { choose(area) } label: {
            // The family's name, the same one the next screen, Patterns and the filter use, and a few of its words.
            VStack(alignment: .leading, spacing: 4) {
                Spacer()
                Text(area.plainName).font(.system(size: 26, weight: .semibold, design: .serif))
                Text(words.joined(separator: ", ")).font(.subheadline.weight(.medium)).opacity(0.85)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 200, alignment: .leading)
            .padding(18)
            .background(LinearGradient(colors: [area.color.opacity(0.82), area.color], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                if selection == area {
                    RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.ink.opacity(0.6), lineWidth: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(area.plainName), \(area.title.lowercased()): \(area.words.prefix(3).joined(separator: ", "))")
    }
}

struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}

/// The words for the area you tapped, then a few from each other area, since feelings come mixed
/// ("sad but calm"). Pick up to four, then, optionally, how strongly.
struct EmotionPicker: View {
    let area: FeelingArea
    @Binding var selection: [String]
    @Binding var intensity: Int?
    let next: () -> Void
    static let limit = 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Which words fit best?").font(Theme.Fonts.title)
                Text("Pick up to \(Self.limit). Mixed is normal.").font(.subheadline).foregroundStyle(.secondary)
                chips(area.words, family: area).padding(.top, 18)

                Text("Anything else in there?").font(.system(size: 20, weight: .semibold, design: .serif))
                    .padding(.top, 30)
                ForEach(FeelingArea.allCases.filter { $0 != area }) { other in
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(other.plainName)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(other.words.prefix(10), id: \.self) { word in chip(word, family: other) }
                            }
                            .padding(.horizontal, Theme.Space.margin)
                        }
                        .padding(.horizontal, -Theme.Space.margin)
                    }
                    .padding(.top, 12)
                }

                if !selection.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("How strongly?").font(.system(size: 20, weight: .semibold, design: .serif))
                        HStack(spacing: 8) {
                            ForEach(1...3, id: \.self) { level in
                                let on = intensity == level
                                Button { withAnimation(.snappy(duration: 0.15)) { intensity = on ? nil : level } } label: {
                                    Text(CheckIn.intensityWords[level - 1].prefix(1).uppercased() + CheckIn.intensityWords[level - 1].dropFirst())
                                        .font(.body.weight(.medium))
                                        .frame(maxWidth: .infinity, minHeight: 42)
                                        .foregroundStyle(on ? Theme.onFill : Theme.chipText)
                                        .background(on ? Theme.accentFill : Theme.well, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .sensoryFeedback(.selection, trigger: on)
                                .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    }
                    .padding(.top, 30)
                    .transition(.opacity)
                }
                Color.clear.frame(height: 80)
            }
            .padding(.horizontal, Theme.Space.margin).padding(.vertical, 12)
            .afterwordStyle()
        }
        .background { Backdrop(tint: area.color) }
        .navigationTitle(area.plainName)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button(nextTitle, action: next)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(selection.isEmpty)
                .padding(.horizontal, Theme.Space.margin).padding(.bottom, 8)
                .background { BottomFade() }
        }
    }

    private var nextTitle: String {
        selection.isEmpty ? "Next" : "Next: " + selection.map { $0.lowercased() }.joined(separator: ", ")
    }

    private func chips(_ words: [String], family: FeelingArea) -> some View {
        WrapLayout(spacing: 8) { ForEach(words, id: \.self) { chip($0, family: family) } }
    }

    private func chip(_ word: String, family: FeelingArea) -> some View {
        let on = selection.contains(word)
        let full = !on && selection.count >= Self.limit
        return Button {
            withAnimation(.snappy(duration: 0.15)) {
                if on { selection.removeAll { $0 == word } }
                else if !full { selection.append(word) }
            }
        } label: {
            Text(word.localizedCapitalized)
                .font(.body.weight(.medium))
                .foregroundStyle(on ? Color.white : family.textColor)
                .padding(.horizontal, 16).frame(minHeight: 42)
                .background(on ? AnyShapeStyle(family.textColor) : AnyShapeStyle(family.color.opacity(0.13)), in: Capsule())
                .opacity(full ? 0.4 : 1)
                .fixedSize()
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: on)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A short fade from the canvas behind a pinned bottom button, so content scrolls away under it.
struct BottomFade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: Theme.canvas.opacity(0), location: 0), .init(color: Theme.canvas, location: 0.4)],
                       startPoint: .top, endPoint: .bottom)
            .padding(.top, -24)
            .ignoresSafeArea()
    }
}

/// "I'm feeling proud & good", then what you're doing, who with, optional ratings and a note.
struct CheckInDetails: View {
    @Binding var checkIn: CheckIn
    let complete: () -> Void
    @State private var moreDetail = false

    var body: some View {
        let area = checkIn.area
        CardList(tint: area?.color) {
            Section {
                VStack(spacing: 4) {
                    Text("I\u{2019}m feeling" + (checkIn.intensityWord.map { " \($0)" } ?? ""))
                        .font(.system(size: 22, design: .serif)).italic().foregroundStyle(.secondary)
                    (checkIn.coloredFeelingText ?? Text("…"))
                        .font(Theme.Fonts.display)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .listRowBackground(Color.clear)
            }
            Section {
                ChipChoice(options: FeelingArea.doing,
                           selection: Binding(get: { checkIn.doing ?? [] }, set: { checkIn.doing = $0 }))
            } header: { SectionLabel("What are you doing?") }
            Section {
                ChipChoice(options: FeelingArea.with,
                           selection: Binding(get: { checkIn.with ?? [] }, set: { checkIn.with = $0 }))
            } header: { SectionLabel("Who are you with?") }
            Section {
                TextField("A word or a sentence, optional", text: $checkIn.note, axis: .vertical)
                    .lineLimit(2...6)
            } header: { SectionLabel("Anything on your mind?") }
            Section {
                DisclosureGroup("Energy, sleep, stress, connection", isExpanded: $moreDetail) {
                    ForEach(CheckIn.Measure.allCases) { measure in
                        RatingRow(measure: measure, value: $checkIn.ratings[measure])
                    }
                }
                .tint(Theme.ink3)
            } footer: {
                Text("Optional. These draw your trend lines in History.").foregroundStyle(.secondary)
            }
            Color.clear.frame(height: 40).listRowBackground(Color.clear)
        }
        .navigationTitle("Check in")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { moreDetail = !checkIn.ratings.isEmpty }
        .safeAreaInset(edge: .bottom) {
            Button("Save check-in", action: complete)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, Theme.Space.margin).padding(.bottom, 8)
                .background { BottomFade() }
        }
    }
}

/// Multi-select chips that wrap. Activities and company are neutral; picked ones turn oxblood.
struct ChipChoice: View {
    let options: [String]
    @Binding var selection: [String]
    var body: some View {
        WrapLayout(spacing: 8) {
            ForEach(options, id: \.self) { option in
                let on = selection.contains(option)
                Button {
                    if on { selection.removeAll { $0 == option } } else { selection.append(option) }
                } label: {
                    NeutralChip(text: option, selected: on).fixedSize()
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: on)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }
}

/// A 1–5 rating as five tappable dots with words at either end.
struct RatingRow: View {
    let measure: CheckIn.Measure
    @Binding var value: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(measure.question, systemImage: measure.symbol)
                .labelStyle(TintedIconLabel(color: measure.textColor))
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { n in
                    let selected = value == n
                    Button {
                        withAnimation(.snappy(duration: 0.15)) { value = selected ? nil : n }
                    } label: {
                        Text("\(n)")
                            .font(.subheadline.weight(selected ? .bold : .regular))
                            .foregroundStyle(selected ? Color.white : .primary)
                            .frame(width: 40, height: 40)
                            .background(selected ? AnyShapeStyle(measure.textColor) : AnyShapeStyle(Theme.well), in: Circle())
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: selected)
                    .accessibilityLabel("\(n), \(measure.describe(n))")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                Text(measure.ends.low)
                Spacer()
                Text(measure.ends.high)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

struct TintedIconLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(color).frame(width: 22)
            configuration.title.font(.subheadline.weight(.medium))
        }
    }
}

/// The compact summary shown in lists.
struct CheckInSummary: View {
    let checkIn: CheckIn
    var showDate = true
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let area = checkIn.area, let words = checkIn.coloredFeelingText {
                    HStack(spacing: 8) {
                        Circle().fill(area.color).frame(width: 10, height: 10)
                        (checkIn.intensityWord.map { Text($0 + " ").foregroundColor(Theme.ink3) } ?? Text("")) + words
                    }
                    .font(.subheadline.weight(.semibold))
                } else if checkIn.mood != .unassigned { MoodBadge(mood: checkIn.mood) } else { Text("Check-in").font(.subheadline.weight(.medium)) }
                Spacer()
                Text(showDate ? checkIn.date.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute())
                              : checkIn.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption).foregroundStyle(.tertiary)
            }
            if !checkIn.ratings.isEmpty {
                HStack(spacing: 14) {
                    ForEach(CheckIn.Measure.allCases.filter { checkIn.ratings[$0] != nil }) { m in
                        Label("\(checkIn.ratings[m] ?? 0)", systemImage: m.symbol)
                            .font(.caption.monospacedDigit())
                            .labelStyle(TintedIconLabel(color: m.textColor))
                            .accessibilityLabel("\(m.label) \(checkIn.ratings[m] ?? 0) of 5")
                    }
                }
            }
            let context = ((checkIn.doing ?? []) + (checkIn.with ?? [])).joined(separator: " · ")
            if !context.isEmpty { Text(context).font(.caption).foregroundStyle(.secondary) }
            if !checkIn.note.isEmpty {
                Text(checkIn.note).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Chart, trends, reminder and the full list of check-ins.
struct CheckInsSection: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var reminder = CheckInReminder.shared
    @State private var visible = Set(CheckIn.Measure.allCases)
    private var points: [CheckIns.Point] { CheckIns.points(library.checkIns).filter { visible.contains($0.measure) } }
    private var chartRange: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: Date())
        return (Calendar.current.date(byAdding: .day, value: -29, to: today) ?? today)...today.addingTimeInterval(86_400)
    }

    var body: some View {
        Section {
            if library.checkIns.isEmpty {
                Text("Daily check-ins take 30 seconds: where you are on the mood grid, a few words, what you're doing and who with. Your trends appear here.")
                    .foregroundStyle(.secondary)
            } else if CheckIns.points(library.checkIns).isEmpty {
                Text("Add energy, sleep, stress or connection to a check-in to see your trends here.")
                    .font(.subheadline).foregroundStyle(.secondary)
                NavigationLink { CheckInListView() } label: {
                    LabeledContent("All check-ins", value: "\(library.checkIns.count)")
                }
            } else {
                Chart(points) { point in
                    LineMark(x: .value("Day", point.date, unit: .day), y: .value("Rating", point.value))
                        .foregroundStyle(by: .value("Measure", point.measure.label))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Day", point.date, unit: .day), y: .value("Rating", point.value))
                        .foregroundStyle(by: .value("Measure", point.measure.label))
                        .symbolSize(18)
                }
                .chartForegroundStyleScale(domain: CheckIn.Measure.allCases.map(\.label), range: CheckIn.Measure.allCases.map(\.color))
                .chartYScale(domain: 1...5)
                .chartXScale(domain: chartRange)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisGridLine().foregroundStyle(Theme.line)
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Theme.ink3)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [1, 3, 5]) { _ in
                        AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel().foregroundStyle(Theme.ink3)
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 170)
                .padding(.vertical, 8)
                .accessibilityLabel("Check-in ratings over the last 30 days")
                HStack(spacing: 8) {
                    ForEach(CheckIn.Measure.allCases) { m in
                        let on = visible.contains(m)
                        Button {
                            if on, visible.count > 1 { visible.remove(m) } else { visible.insert(m) }
                        } label: {
                            Label(m.label, systemImage: m.symbol)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .foregroundStyle(on ? m.textColor : Theme.ink2)
                                .background(on ? m.color.opacity(0.16) : Theme.well, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .labelStyle(.titleOnly)
                ForEach(CheckIns.changes(library.checkIns), id: \.measure) { change in
                    Text(CheckIns.sentence(for: change)).font(.subheadline)
                }
                NavigationLink {
                    CheckInListView()
                } label: {
                    LabeledContent("All check-ins", value: "\(library.checkIns.count)")
                }
            }
        } header: {
            SectionLabel("Check-ins, last 30 days")
        } footer: {
            let streak = CheckIns.streak(library.checkIns)
            if streak > 1 { Text("\(streak) days in a row.").foregroundStyle(.secondary) }
        }
        Section {
            Toggle("Check-in reminder", isOn: Binding(get: { reminder.enabled }, set: { on in Task { await reminder.update(enabled: on, time: reminder.time) } }))
            if reminder.enabled {
                DatePicker("Time", selection: Binding(get: { reminder.time }, set: { t in Task { await reminder.update(enabled: true, time: t) } }),
                           displayedComponents: .hourAndMinute)
            }
            Toggle("Voice check-in reminder", isOn: Binding(get: { reminder.voiceEnabled }, set: { on in Task { await reminder.updateVoice(enabled: on, time: reminder.voiceTime) } }))
            if reminder.voiceEnabled {
                DatePicker("Time", selection: Binding(get: { reminder.voiceTime }, set: { t in Task { await reminder.updateVoice(enabled: true, time: t) } }),
                           displayedComponents: .hourAndMinute)
            }
        } header: {
            SectionLabel("Reminders")
        } footer: {
            Group {
                if reminder.denied { Text("Notifications are off for Afterword. Turn them on in Settings → Notifications → Afterword.") }
                else { Text("Gentle daily notifications, scheduled on this iPhone. Tapping the voice reminder opens Afterword already recording.") }
            }
            .foregroundStyle(.secondary)
        }
    }
}

struct CheckInListView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var editing: CheckIn?
    var body: some View {
        CardList {
            ForEach(library.checkIns.sorted { $0.date > $1.date }) { checkIn in
                Button { editing = checkIn } label: { CheckInSummary(checkIn: checkIn) }
                    .buttonStyle(.plain)
                    .swipeActions { Button(role: .destructive) { library.deleteCheckIn(checkIn.id) } label: { Label("Delete", systemImage: "trash") } }
            }
        }
        .navigationTitle("Check-ins")
        .sheet(item: $editing) { CheckInView(editing: $0) }
    }
}

/// Pick a note's feelings from the same words the check-in uses, up to three, in their family colours.
struct FeelingEditor: View {
    let initial: [String]
    let save: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [String] = []

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    Text("Pick up to three words that fit how this note felt. They replace Afterword AI's guess.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                ForEach(FeelingArea.allCases) { area in
                    Section {
                        WrapLayout(spacing: 8) {
                            ForEach(area.words, id: \.self) { word in
                                let on = picked.contains(word)
                                Button {
                                    withAnimation(.snappy(duration: 0.15)) {
                                        if on { picked.removeAll { $0 == word } } else if picked.count < 3 { picked.append(word) }
                                    }
                                } label: {
                                    Text(word)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(on ? Color.white : area.textColor)
                                        .padding(.horizontal, 14).frame(minHeight: 36)
                                        .background(on ? AnyShapeStyle(area.textColor) : AnyShapeStyle(area.color.opacity(0.13)), in: Capsule())
                                        .fixedSize()
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 6)
                    } header: { SectionLabel(area.plainName) }
                }
            }
            .navigationTitle("Feelings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(picked); dismiss() }.fontWeight(.semibold)
                }
            }
            .onAppear {
                // Keep the AI's words that the grid knows, so editing starts from what's shown.
                picked = Array(initial.map { $0.lowercased() }.filter { word in FeelingArea.allCases.contains { $0.words.contains(word) } }.prefix(3))
            }
        }
    }
}
