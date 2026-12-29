import Foundation
import HealthKit

/// What Apple Health knows about one day, as totals. The night's sleep belongs to the day you woke up.
struct HealthDay: Codable, Equatable, Sendable {
    var date: Date
    /// Hours asleep.
    var sleep: Double?
    /// Minutes of exercise.
    var exercise: Double?
    var steps: Double?
    /// "Running", "Yoga".
    var workouts: [String] = []
    var restingHeart: Double?
    /// Heart rate variability, in milliseconds.
    var variability: Double?
    var mindful: Double?

    var isEmpty: Bool {
        sleep == nil && exercise == nil && steps == nil && workouts.isEmpty && restingHeart == nil && variability == nil && mindful == nil
    }

    static func hours(_ value: Double) -> String {
        let minutes = Int((value * 60).rounded())
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// Under a day in History: "Slept 7h 10m · Running, 32 min". Nil when there's neither.
    var short: String? {
        var parts: [String] = []
        if let sleep, sleep > 0.5 { parts.append("Slept \(Self.hours(sleep))") }
        let minutes = exercise.map { Int($0.rounded()) } ?? 0
        if let first = workouts.first { parts.append(minutes > 0 ? "\(first), \(minutes) min" : first) }
        else if minutes >= 10 { parts.append("\(minutes) min of exercise") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Everything, for Afterword AI.
    var line: String {
        var parts: [String] = []
        if let sleep { parts.append("slept \(Self.hours(sleep))") }
        if let exercise, exercise >= 1 { parts.append("\(Int(exercise.rounded())) min exercise") }
        if !workouts.isEmpty { parts.append("workouts: \(workouts.joined(separator: ", ").lowercased())") }
        if let steps { parts.append("\(Int(steps.rounded())) steps") }
        if let restingHeart { parts.append("resting heart rate \(Int(restingHeart.rounded()))") }
        if let variability { parts.append("heart rate variability \(Int(variability.rounded())) ms") }
        if let mindful, mindful >= 1 { parts.append("\(Int(mindful.rounded())) mindful min") }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + ": " + parts.joined(separator: ", ")
    }

    /// Hours asleep per waking day. An iPhone and a watch both write the same night, so overlapping stretches count once.
    static func sleepByDay(_ stretches: [DateInterval], calendar: Calendar = .current) -> [Date: Double] {
        var totals: [Date: Double] = [:]
        var open: DateInterval?
        func close(_ stretch: DateInterval) {
            // Anything ending in the evening is the start of the next day's night.
            let day = calendar.startOfDay(for: stretch.end.addingTimeInterval(5 * 3_600))
            totals[day, default: 0] += stretch.duration / 3_600
        }
        for stretch in stretches.sorted(by: { $0.start < $1.start }) {
            if let current = open, stretch.start <= current.end {
                open = DateInterval(start: current.start, end: max(current.end, stretch.end))
            } else {
                if let current = open { close(current) }
                open = stretch
            }
        }
        if let current = open { close(current) }
        return totals
    }
}

/// Reads daily totals from Apple Health.
struct HealthReader {
    let store: HKHealthStore

    static var types: Set<HKObjectType> {
        [HKCategoryType(.sleepAnalysis), HKCategoryType(.mindfulSession), HKObjectType.workoutType(),
         HKQuantityType(.stepCount), HKQuantityType(.appleExerciseTime), HKQuantityType(.restingHeartRate), HKQuantityType(.heartRateVariabilitySDNN)]
    }

    func days(from start: Date, to end: Date = Date(), calendar: Calendar = .current) async throws -> [Date: HealthDay] {
        let start = calendar.startOfDay(for: start)
        let window = HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-12 * 3_600), end: end)
        var days: [Date: HealthDay] = [:]
        func set(_ date: Date, _ change: (inout HealthDay) -> Void) {
            let day = calendar.startOfDay(for: date)
            guard day >= start else { return }
            var value = days[day] ?? HealthDay(date: day)
            change(&value); days[day] = value
        }

        async let steps = totals(.stepCount, .count(), .cumulativeSum, start, end)
        async let exercise = totals(.appleExerciseTime, .minute(), .cumulativeSum, start, end)
        async let heart = totals(.restingHeartRate, HKUnit.count().unitDivided(by: .minute()), .discreteAverage, start, end)
        async let variability = totals(.heartRateVariabilitySDNN, .secondUnit(with: .milli), .discreteAverage, start, end)
        for (day, value) in try await steps { set(day) { $0.steps = value } }
        for (day, value) in try await exercise { set(day) { $0.exercise = value } }
        for (day, value) in try await heart { set(day) { $0.restingHeart = value } }
        for (day, value) in try await variability { set(day) { $0.variability = value } }

        let asleep = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        let nights = try await HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: window)],
                                                       sortDescriptors: []).result(for: store)
        let stretches = nights.filter { asleep.contains($0.value) }.map { DateInterval(start: $0.startDate, end: $0.endDate) }
        for (day, hours) in HealthDay.sleepByDay(stretches, calendar: calendar) { set(day) { $0.sleep = hours } }

        let mindful = try await HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.mindfulSession), predicate: window)],
                                                        sortDescriptors: []).result(for: store)
        for session in mindful { set(session.startDate) { $0.mindful = ($0.mindful ?? 0) + session.endDate.timeIntervalSince(session.startDate) / 60 } }

        let workouts = try await HKSampleQueryDescriptor(predicates: [.workout(window)], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)
        for workout in workouts {
            set(workout.startDate) { let name = Self.name(workout.workoutActivityType); if !$0.workouts.contains(name) { $0.workouts.append(name) } }
        }
        return days.filter { !$0.value.isEmpty }
    }

    private func totals(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ options: HKStatisticsOptions, _ start: Date, _ end: Date) async throws -> [(Date, Double)] {
        let samples = HKSamplePredicate.quantitySample(type: HKQuantityType(id), predicate: HKQuery.predicateForSamples(withStart: start, end: end))
        let query = HKStatisticsCollectionQueryDescriptor(predicate: samples, options: options, anchorDate: start, intervalComponents: DateComponents(day: 1))
        return try await query.result(for: store).statistics().compactMap { day in
            let value = options == .cumulativeSum ? day.sumQuantity() : day.averageQuantity()
            return value.map { (day.startDate, $0.doubleValue(for: unit)) }
        }
    }

    static func name(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: "Running"
        case .walking: "Walking"
        case .cycling: "Cycling"
        case .hiking: "Hiking"
        case .swimming: "Swimming"
        case .yoga: "Yoga"
        case .pilates: "Pilates"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "Strength"
        case .highIntensityIntervalTraining: "Intervals"
        case .coreTraining: "Core"
        case .rowing: "Rowing"
        case .elliptical, .stairClimbing, .stairs, .mixedCardio: "Cardio"
        case .soccer: "Soccer"
        case .basketball: "Basketball"
        case .tennis, .pickleball, .badminton, .squash: "Racket sport"
        case .climbing: "Climbing"
        case .socialDance, .cardioDance: "Dancing"
        case .boxing, .kickboxing, .martialArts: "Martial arts"
        case .golf: "Golf"
        case .hockey: "Hockey"
        default: "Workout"
        }
    }
}
