import SwiftUI

/// Patterns across every note: how they felt, by kind of feeling and by word, and what keeps coming up.
struct InsightsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    /// Every note's feeling mix added together, as shares of the whole.
    private var feelings: [FeelingShare] {
        var totals: [String: Double] = [:]
        for note in library.notes { for part in note.insight?.mix ?? [] { totals[part.feeling.lowercased(), default: 0] += part.share } }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.map { FeelingShare(feeling: $0.key, share: $0.value / sum) }
            .sorted { $0.share != $1.share ? $0.share > $1.share : $0.feeling < $1.feeling }
    }
    /// The same, grouped into the four kinds of feeling, as a strip.
    private var families: [(FeelingArea, Double)] {
        var totals: [FeelingArea: Double] = [:]
        for part in feelings { if let area = FeelingColor.area(of: part.feeling) { totals[area, default: 0] += part.share } }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return FeelingArea.allCases.compactMap { area in totals[area].map { (area, $0 / sum) } }
    }
    private var topics: [(String, Int)] {
        var counts: [String: Int] = [:]
        for note in library.notes {
            for topic in Set(note.topics.map { $0.lowercased() }) where TextAnalysis.isUseful(topic) { counts[topic, default: 0] += 1 }
        }
        // Most mentioned first, then alphabetically. Spelled out: CI's compiler times out on the one-line version.
        let pairs: [(String, Int)] = counts.map { (key: String, value: Int) -> (String, Int) in (key, value) }
        let sorted = pairs.sorted { (a: (String, Int), b: (String, Int)) -> Bool in
            if a.1 != b.1 { return a.1 > b.1 }
            return a.0 < b.0
        }
        return Array(sorted.prefix(12))
    }
    private var reflected: Int { library.notes.filter { $0.insight?.isDeep == true }.count }

    var body: some View {
        NavigationStack {
            CardList {
                Section {
                    if feelings.isEmpty {
                        Text("Once a few notes have been reflected on, how they felt shows up here.").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            familyStrip
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(families, id: \.0) { area, share in
                                    HStack {
                                        Circle().fill(area.color).frame(width: 10, height: 10)
                                        Text(area.plainName).foregroundStyle(.primary)
                                        Spacer()
                                        Text(share.formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                    .font(.subheadline)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                } header: { SectionLabel("How your notes felt") }
                if !feelings.isEmpty {
                    Section {
                        FeelingWords(mix: Array(feelings.prefix(8)), showPercent: true)
                            .font(.body.weight(.medium)).padding(.vertical, 6)
                    } header: { SectionLabel("Feelings that come up most") }
                }
                Section {
                    if topics.isEmpty {
                        Text("Topics appear here as you record more.").foregroundStyle(.secondary)
                    } else {
                        WrapLayout(spacing: 8) {
                            ForEach(topics, id: \.0) { topic, count in
                                NeutralChip(text: "\(topic.localizedCapitalized)  \(count)").fixedSize()
                            }
                        }
                        .padding(.vertical, 6)
                    }
                } header: { SectionLabel("What keeps coming up") } footer: {
                    Text("From \(library.notes.count) \(library.notes.count == 1 ? "note" : "notes"), \(reflected) reflected on by Afterword AI. A description of what you said, not a measure of your wellbeing.")
                        .foregroundStyle(.secondary)
                }
            }
            .edgeFades(top: false)
            .navigationTitle("Patterns")
            .toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
    }

    private var familyStrip: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(families, id: \.0) { area, share in
                    area.color.frame(width: max(6, (geo.size.width - 2 * Double(families.count - 1)) * share))
                }
            }
        }
        .frame(height: 12)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityElement()
        .accessibilityLabel(families.map { "\($0.0.plainName) \(Int(($0.1 * 100).rounded())) percent" }.joined(separator: ", "))
    }
}

extension FeelingArea {
    /// A dot for menus, which tint ordinary symbols one colour.
    var menuDot: UIImage {
        (UIImage(systemName: "circle.fill") ?? UIImage()).withTintColor(UIColor(color), renderingMode: .alwaysOriginal)
    }
    /// The family a note mostly felt like: its strongest feeling, or the mood you gave it.
    static func of(_ note: VoiceNote) -> FeelingArea? {
        if let top = note.insight?.mix.first, let area = FeelingColor.area(of: top.feeling) { return area }
        switch note.mood != .unassigned ? note.mood : (note.insight?.suggestedMood ?? .unassigned) {
        case .happy, .excited: return .highPleasant
        case .calm: return .lowPleasant
        case .sad: return .lowUnpleasant
        case .anxious, .frustrated: return .highUnpleasant
        case .mixed, .unassigned: return nil
        }
    }
    /// A friendly name for the family: "Tense", "Bright", "Heavy", "Settled".
    var plainName: String {
        switch self {
        case .highUnpleasant: "Tense"
        case .highPleasant: "Bright"
        case .lowUnpleasant: "Heavy"
        case .lowPleasant: "Settled"
        }
    }
}
