import SwiftUI

struct InsightsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    private var labels: [VoiceNote] { library.notes.filter { $0.mood != .unassigned } }
    private var topics: [(String, Int)] {
        var counts: [String: Int] = [:]
        for note in library.notes {
            for topic in Set(note.topics) { counts[topic, default: 0] += 1 }
        }
        let sorted: [(String, Int)] = counts.map { (key: String, value: Int) in (key, value) }
            .sorted { (a: (String, Int), b: (String, Int)) -> Bool in
                a.1 == b.1 ? a.0 < b.0 : a.1 > b.1
            }
        return Array(sorted.prefix(10))
    }
    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    Text("Notice what keeps coming up.").font(.title2.weight(.semibold))
                    Text("Based on \(library.notes.count) imported notes and \(labels.count) mood labels you added.")
                }
                Section("Your mood labels · all time") {
                    if labels.isEmpty { Text("Label how you felt in a few notes to see patterns here.").foregroundStyle(.secondary) }
                    ForEach(Mood.allCases.filter { $0 != .unassigned }) { mood in
                        let count = labels.filter { $0.mood == mood }.count
                        if count > 0 { LabeledContent(mood.rawValue.capitalized, value: "\(count) notes") }
                    }
                }
                Section("Recurring topics · notes mentioning each") {
                    if topics.isEmpty { Text("Process recordings or add topics to see recurring subjects.").foregroundStyle(.secondary) }
                    ForEach(topics, id: \.0) { topic in LabeledContent(topic.0.capitalized, value: "\(topic.1)") }
                }
                Section { Text("These counts describe the notes you imported and labeled. They do not measure your overall wellbeing.").font(.caption).foregroundStyle(.secondary) }
            }.navigationTitle("Reflections").toolbar { Button("Done") { dismiss() } }
        }
    }
}

