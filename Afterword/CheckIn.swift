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
        guard let emotions, !emotions.isEmpty else { return feelingText.map { Text($0).foregroundColor(area?.textColor ?? Theme.ink) } }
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
        /// A word for each step, 1 to 5, shown as you slide.
        var levelWords: [String] {
            switch self {
            case .energy: ["Drained", "Low", "Steady", "Good", "Buzzing"]
            case .sleep: ["Awful", "Restless", "Okay", "Well", "Deeply"]
            case .stress: ["None", "A little", "Some", "A lot", "Overwhelmed"]
            case .connection: ["Alone", "Distant", "Okay", "Close", "Connected"]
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
                         // Its place on the field ("low energy, pleasant") only when there's no energy rating of your own to contradict.
                         + (families.count > 1 ? " (a mix)" : ratings[.energy] == nil ? area.map { " (\($0.title.lowercased()))" } ?? "" : ""))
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

    /// One short, true thing to say after a check-in: how it compares with the one before, or the streak.
    static func remark(for new: CheckIn, among all: [CheckIn], calendar: Calendar = .current) -> String {
        let previous = all.filter { $0.id != new.id && $0.date < new.date }.max { $0.date < $1.date }
        if let previous {
            let changes = CheckIn.Measure.allCases.compactMap { m -> (CheckIn.Measure, Int)? in
                guard let now = new.ratings[m], let before = previous.ratings[m], now != before else { return nil }
                return (m, now - before)
            }
            if let (measure, change) = changes.max(by: { abs($0.1) < abs($1.1) }) {
                switch measure {
                case .energy: return change > 0 ? "More energy than last time." : "Less energy than last time."
                case .sleep: return change > 0 ? "Better sleep than last time." : "Rougher sleep than last time."
                case .stress: return change > 0 ? "More stress than last time." : "Less stress than last time."
                case .connection: return change > 0 ? "Closer to people than last time." : "Further from people than last time."
                }
            }
        }
        let days = streak(all.filter { $0.id != new.id } + [new], now: new.date, calendar: calendar)
        return days > 1 ? "\(days) days in a row." : previous == nil ? "Your first check-in." : "Noted."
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

/// A check-in on one screen: drag to how you feel, tap a word or two, slide what else you want to say, done.
struct CheckInView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var checkIn: CheckIn
    @State private var spot: FeelingSpot
    @State private var touched: Bool
    @State private var remark: String?
    @State private var confirmDelete = false
    @State private var showAllWords = false
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var size
    private let isNew: Bool
    static let wordLimit = 4

    init(editing: CheckIn? = nil) {
        _checkIn = State(initialValue: editing ?? CheckIn())
        let area = editing?.area ?? editing?.emotions?.first.flatMap { FeelingColor.area(of: $0) }
        _spot = State(initialValue: area.map { FeelingSpot(area: $0, intensity: editing?.intensity) } ?? .middle)
        _touched = State(initialValue: area != nil)
        isNew = editing == nil
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                heading.padding(.top, 2)
                // Out of the way while you type, so the note stays in view above the keyboard.
                if !typing {
                    FeelingField(spot: $spot, touched: $touched).frame(height: size.isAccessibilitySize ? 160 : 214).padding(.top, 12)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if touched { wordChips.padding(.bottom, 2) }
                        ratings
                        TextField("Anything else?", text: $checkIn.note, axis: .vertical)
                            .lineLimit(1...5).focused($typing)
                            .padding(.horizontal, 16).padding(.vertical, 15)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .padding(.top, 14).padding(.bottom, 24)
                    .animation(.snappy(duration: 0.25), value: touched)
                    .animation(.snappy(duration: 0.2), value: spot.area)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
            .animation(.snappy, value: typing)
            .padding(.horizontal, Theme.Space.margin)
            .afterwordStyle()
            .background { Backdrop() }
            .safeAreaInset(edge: .bottom) {
                if !typing {
                    Button("Done", action: complete)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!touched)
                        .padding(.horizontal, Theme.Space.margin).padding(.bottom, 8)
                        .background { BottomFade() }
                }
            }
            .navigationTitle(isNew ? "" : checkIn.date.formatted(.dateTime.month().day().hour().minute()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if !isNew {
                    ToolbarItem(placement: .destructiveAction) {
                        Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete check-in")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
            }
        }
        .overlay {
            if let remark {
                CheckInDone(spot: spot, remark: remark, week: week) { dismiss() }.transition(.opacity)
            }
        }
        // Dragging the shape down mustn't pull the sheet away with it.
        .interactiveDismissDisabled()
        .sensoryFeedback(.success, trigger: remark != nil)
        .onChange(of: spot.area) { showAllWords = false }
        .confirmationDialog("Delete this check-in?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete check-in", role: .destructive) { library.deleteCheckIn(checkIn.id); dismiss() }
        } message: { Text("This can't be undone.") }
    }

    /// The questions as one card, like any group of rows in iOS; a drag along a row fills it.
    private var ratings: some View {
        let measures = CheckIn.Measure.allCases.filter { $0 != .sleep || askSleep }
        return VStack(spacing: 0) {
            ForEach(measures) { measure in
                RatingBar(measure: measure, value: $checkIn.ratings[measure])
                    .overlay(alignment: .bottom) {
                        if measure != measures.last { Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, 52) }
                    }
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var heading: some View {
        Group {
            if touched {
                Text(CheckIn.intensityWords[spot.intensity - 1].localizedCapitalized.replacingOccurrences(of: "Little", with: "little")
                     + " " + spot.area.plainName.lowercased())
                    .foregroundStyle(spot.area.textColor)
            } else {
                Text("How are you feeling?")
            }
        }
        .font(Theme.Fonts.title)
        .contentTransition(.opacity)
        .animation(.snappy(duration: 0.2), value: spot)
    }

    // MARK: Words

    private var words: [String] { checkIn.emotions ?? [] }

    /// What you've picked first (words from elsewhere on the field stay as you move, so "sad but calm" is two spots),
    /// then the likeliest words for this spot, with the rest behind one more tap.
    private var wordChips: some View {
        let area = spot.area
        let kept = words.filter { !area.words.contains($0) }
        let shown = showAllWords ? area.words : area.words.enumerated().filter { $0.offset < 7 || words.contains($0.element) }.map(\.element)
        return WrapLayout(spacing: 7) {
            ForEach(kept + shown, id: \.self) { chip($0) }
            if !showAllWords, shown.count < area.words.count {
                Button { withAnimation(.snappy) { showAllWords = true } } label: {
                    Image(systemName: "ellipsis").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 14).frame(minHeight: 36).background(Theme.card, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More words")
            }
        }
        .id(area)
        .transition(.opacity)
    }

    private func chip(_ word: String) -> some View {
        let family = FeelingColor.area(of: word) ?? spot.area
        let on = words.contains(word)
        let full = !on && words.count >= Self.wordLimit
        return Button {
            withAnimation(.bouncy(duration: 0.25)) {
                if on { checkIn.emotions = words.filter { $0 != word } } else if !full { checkIn.emotions = words + [word] }
            }
        } label: {
            Text(word.prefix(1).uppercased() + word.dropFirst())
                .font(.subheadline.weight(.medium))
                .foregroundStyle(on ? Color(uiColor: .systemBackground) : family.textColor)
                .padding(.horizontal, 13).frame(minHeight: 36)
                .background(on ? AnyShapeStyle(family.textColor) : AnyShapeStyle(family.color.opacity(0.14)), in: Capsule())
                .opacity(full ? 0.4 : 1)
                .fixedSize()
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: on)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Last night's sleep only needs saying once a day.
    private var askSleep: Bool {
        !isNew || !library.checkIns.contains { Calendar.current.isDateInToday($0.date) && $0.ratings[.sleep] != nil }
    }

    /// The last seven days, oldest first, and whether each has a check-in.
    private var week: [(day: Date, done: Bool)] {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        let days = Set(library.checkIns.map { calendar.startOfDay(for: $0.date) })
        return (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }.map { ($0, days.contains($0)) }
    }

    private func complete() {
        // The first word picked leads; its own family sets the mood used by charts and filters.
        let first = checkIn.emotions?.first
        let area = first.flatMap { FeelingColor.area(of: $0) } ?? spot.area
        checkIn.area = area
        checkIn.mood = area.mood(for: first)
        checkIn.intensity = spot.intensity
        library.saveCheckIn(checkIn)
        guard isNew else { dismiss(); return }
        withAnimation(.snappy) { remark = CheckIns.remark(for: checkIn, among: library.checkIns) }
    }
}

/// A moment at the end: your shape, one thing that changed, and the week filling in. Goes away by itself.
struct CheckInDone: View {
    let spot: FeelingSpot
    let remark: String
    let week: [(day: Date, done: Bool)]
    let close: () -> Void
    @State private var shown = false

    var body: some View {
        VStack(spacing: 28) {
            FeelingBlob(spot: spot).frame(width: 190, height: 190).scaleEffect(shown ? 1 : 0.3)
            Text(remark).font(Theme.Fonts.title).multilineTextAlignment(.center)
            HStack(spacing: 14) {
                ForEach(Array(week.enumerated()), id: \.offset) { index, item in
                    VStack(spacing: 8) {
                        Circle().fill(item.done ? AnyShapeStyle(spot.area.color) : AnyShapeStyle(Theme.well))
                            .frame(width: 26, height: 26)
                            .scaleEffect(shown ? 1 : 0.2)
                            .animation(.bouncy.delay(0.15 + Double(index) * 0.06), value: shown)
                        Text(item.day.formatted(.dateTime.weekday(.narrow))).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(week.filter(\.done).count) of the last 7 days checked in")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .afterwordStyle()
        .background { Backdrop(tint: spot.area.color) }
        .contentShape(Rectangle())
        .onTapGesture(perform: close)
        .accessibilityAction(.escape, close)
        .onAppear { withAnimation(.bouncy(duration: 0.6)) { shown = true } }
        .task {
            // Tapping away cancels this; then the sheet is already closing.
            guard (try? await Task.sleep(for: .seconds(2.4))) != nil else { return }
            close()
        }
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

/// Each rating as its own small line: what's usual, where it is now. Tap one to see it larger.
struct CheckInTrendsView: View {
    enum Span: Int, CaseIterable, Identifiable {
        case month = 30, quarter = 90, year = 365
        var id: Int { rawValue }
        var label: String { self == .year ? "Year" : "\(rawValue) days" }
    }
    @EnvironmentObject private var library: LibraryStore
    @State private var span: Span = .month
    @State private var open: CheckIn.Measure?

    var body: some View {
        let points = CheckIns.points(library.checkIns, days: span.rawValue)
        CardList {
            Section {
                Picker("Time", selection: $span) { ForEach(Span.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if points.isEmpty {
                Section {
                    Text(library.checkIns.isEmpty ? "Your trends appear here once you check in."
                         : "No energy, sleep, stress or connection ratings in this time.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            ForEach(CheckIn.Measure.allCases) { measure in
                let mine = points.filter { $0.measure == measure }
                if let last = mine.last { Section { row(measure, mine, now: last.value) } }
            }
            if let change = CheckIns.changes(library.checkIns).max(by: { abs($0.now - $0.before) < abs($1.now - $1.before) }) {
                Section {
                    Text(CheckIns.sentence(for: change)).font(.system(.body, design: .serif)).padding(.vertical, 4)
                }
            }
            if !library.checkIns.isEmpty {
                Section { NavigationLink { CheckInListView() } label: { LabeledContent("All check-ins", value: "\(library.checkIns.count)") } }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(10)
        .edgeFades()
        .navigationTitle("Check-in trends")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }

    private func row(_ measure: CheckIn.Measure, _ points: [CheckIns.Point], now: Double) -> some View {
        let usual = points.map(\.value).reduce(0, +) / Double(points.count)
        let large = open == measure
        return Button { withAnimation(.snappy) { open = large ? nil : measure } } label: {
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) { Image(systemName: measure.symbol).font(.caption.weight(.semibold)); Text(measure.label) }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(measure.textColor)
                        Text("usually \(number(usual))").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if !large { chart(measure, points, axes: false).frame(width: 110, height: 34) }
                    Text(number(now)).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).frame(minWidth: 32, alignment: .trailing)
                }
                if large { chart(measure, points, axes: true).frame(height: 160) }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(measure.label), usually \(number(usual)), now \(number(now)) of 5")
        .accessibilityHint(large ? "Makes the chart small" : "Shows a larger chart")
    }

    private func chart(_ measure: CheckIn.Measure, _ points: [CheckIns.Point], axes: Bool) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: -(span.rawValue - 1), to: today) ?? today
        // Small, the line fills its space; large, it sits on the real dates.
        let first = axes ? start : (points.first?.date ?? start)
        return Chart {
            ForEach(points) { point in
                LineMark(x: .value("Day", point.date), y: .value(measure.label, point.value)).foregroundStyle(measure.color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(x: .value("Day", last.date), y: .value(measure.label, last.value)).foregroundStyle(measure.color).symbolSize(axes ? 60 : 36)
            }
        }
        .chartYScale(domain: axes ? 1...5 : 0.6...5.4)
        .chartXScale(domain: first...max(today, first.addingTimeInterval(86_400)))
        .chartXAxis {
            if axes {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Theme.ink3)
                }
            }
        }
        .chartYAxis {
            if axes {
                AxisMarks(position: .leading, values: [1, 3, 5]) { value in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel { if let level = value.as(Int.self) { Text(measure.levelWords[level - 1]).foregroundStyle(Theme.ink3) } }
                }
            }
        }
        .chartLegend(.hidden)
        .accessibilityHidden(true)
    }
}

/// Settings → Reminders.
struct RemindersView: View {
    @ObservedObject private var reminder = CheckInReminder.shared
    /// "8:00 PM", or both times, or "Off", for the Settings row.
    @MainActor static var summary: String {
        let r = CheckInReminder.shared
        let times = [r.enabled ? r.time : nil, r.voiceEnabled ? r.voiceTime : nil].compactMap { $0 }
        return times.isEmpty ? "Off" : times.map { $0.formatted(date: .omitted, time: .shortened) }.joined(separator: ", ")
    }
    var body: some View {
        CardList {
            Section {
                Toggle("Check in", isOn: Binding(get: { reminder.enabled }, set: { on in Task { await reminder.update(enabled: on, time: reminder.time) } }))
                if reminder.enabled {
                    DatePicker("Time", selection: Binding(get: { reminder.time }, set: { t in Task { await reminder.update(enabled: true, time: t) } }),
                               displayedComponents: .hourAndMinute)
                }
            }
            Section {
                Toggle("Record a voice note", isOn: Binding(get: { reminder.voiceEnabled }, set: { on in Task { await reminder.updateVoice(enabled: on, time: reminder.voiceTime) } }))
                if reminder.voiceEnabled {
                    DatePicker("Time", selection: Binding(get: { reminder.voiceTime }, set: { t in Task { await reminder.updateVoice(enabled: true, time: t) } }),
                               displayedComponents: .hourAndMinute)
                }
            } footer: { Text("Tapping it opens Afterword already recording.").foregroundStyle(.secondary) }
            if reminder.denied {
                Section {
                    WarningLine(text: "Notifications are off for Afterword.")
                    Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .navigationTitle("Reminders")
        .navigationBarTitleDisplayMode(.inline)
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
                    .swipeActions { Button(role: .destructive) { library.deleteCheckIn(checkIn.id) } label: { Label("Delete", systemImage: "trash").foregroundStyle(.white) } }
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
