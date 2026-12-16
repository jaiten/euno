import SwiftUI

/// One feeling and how much of a note it took up, from 0 to 1.
struct FeelingShare: Codable, Equatable, Hashable {
    var feeling: String
    var share: Double
}

/// A colour for every feeling word. Each kind of feeling has its own family, so colour still means something
/// (tense: brick to apricot, heavy: dusk to plum, settled: sage, bright: gold), and each word gets
/// its own shade within the family so two feelings in one note never share a colour.
enum FeelingColor {
    /// Base hue (0–1), saturation and brightness for each family, in light and dark mode.
    private struct Family { let hue: Double; let spread: Double; let sat: Double; let light: Double; let dark: Double }
    private static let families: [FeelingArea: Family] = [
        .highUnpleasant: Family(hue: 0.03, spread: 0.06, sat: 0.62, light: 0.74, dark: 0.92),
        .highPleasant: Family(hue: 0.11, spread: 0.04, sat: 0.70, light: 0.82, dark: 0.95),
        .lowUnpleasant: Family(hue: 0.65, spread: 0.10, sat: 0.38, light: 0.64, dark: 0.86),
        .lowPleasant: Family(hue: 0.45, spread: 0.06, sat: 0.40, light: 0.58, dark: 0.80),
    ]

    /// Extra words people and models use, beyond the check-in grid.
    private static let extra: [String: FeelingArea] = [
        "worried": .highUnpleasant, "uneasy": .highUnpleasant, "on edge": .highUnpleasant, "rushed": .highUnpleasant,
        "upset": .highUnpleasant, "afraid": .highUnpleasant, "agitated": .highUnpleasant, "conflicted": .highUnpleasant,
        "glad": .highPleasant, "grateful": .lowPleasant, "thankful": .lowPleasant, "connected": .lowPleasant,
        "amused": .highPleasant, "eager": .highPleasant, "curious": .highPleasant, "accomplished": .highPleasant,
        "exhausted": .lowUnpleasant, "sleepy": .lowUnpleasant, "low": .lowUnpleasant, "heavy": .lowUnpleasant,
        "stuck": .lowUnpleasant, "unmotivated": .lowUnpleasant, "regretful": .lowUnpleasant, "nostalgic": .lowPleasant,
        "settled": .lowPleasant, "hopeful": .highPleasant, "at peace": .lowPleasant, "light": .lowPleasant,
    ]

    /// Which kind of feeling a word is, or nil if unknown.
    static func area(of feeling: String) -> FeelingArea? {
        let word = feeling.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let area = FeelingArea.allCases.first(where: { $0.words.contains(word) }) { return area }
        if let area = extra[word] { return area }
        // "a bit anxious", "really tired": match on any known word inside.
        for part in word.split(separator: " ").reversed() {
            if let area = FeelingArea.allCases.first(where: { $0.words.contains(String(part)) }) ?? extra[String(part)] { return area }
        }
        return nil
    }

    static func color(for feeling: String) -> Color {
        let word = feeling.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // A stable number per word (Swift's hashValue changes between launches).
        let seed = word.unicodeScalars.reduce(UInt32(2166136261)) { ($0 ^ $1.value) &* 16777619 }
        let step = Double(seed % 7) / 6 - 0.5   // -0.5 … 0.5
        guard let area = area(of: word), let family = families[area] else {
            return Theme.Palette.all[Int(seed % UInt32(Theme.Palette.all.count))]
        }
        let hue = (family.hue + family.spread * step + 1).truncatingRemainder(dividingBy: 1)
        let sat = family.sat + 0.12 * Double((seed >> 3) % 3) / 2 - 0.06
        return Color(UIColor { traits in
            let brightness = (traits.userInterfaceStyle == .dark ? family.dark : family.light) - 0.05 * Double((seed >> 5) % 3)
            return UIColor(hue: hue, saturation: sat, brightness: brightness, alpha: 1)
        })
    }

    /// Two feelings that would land on the same shade get nudged apart.
    static func colors(for feelings: [String]) -> [Color] {
        feelings.map { color(for: $0) }
    }
}

extension NoteInsight {
    /// How the note divided between feelings, adding up to 1: the AI's estimate, or an even split.
    var mix: [FeelingShare] {
        if let feelingMix, !feelingMix.isEmpty {
            let total = feelingMix.reduce(0) { $0 + max(0, $1.share) }
            if total > 0 { return feelingMix.filter { $0.share > 0 }.map { FeelingShare(feeling: $0.feeling, share: $0.share / total) } }
        }
        guard !feelings.isEmpty else { return [] }
        return feelings.map { FeelingShare(feeling: $0, share: 1 / Double(feelings.count)) }
    }

    /// Parses [{"feeling": "tired", "percent": 50}, …] from a model, keeping only named feelings.
    static func parseMix(_ value: Any?) -> [FeelingShare]? {
        guard let list = value as? [Any] else { return nil }
        let shares: [FeelingShare] = list.compactMap { item in
            guard let item = item as? [String: Any],
                  let name = (item["feeling"] as? String ?? item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !name.isEmpty else { return nil }
            let number = (item["percent"] as? NSNumber)?.doubleValue ?? (item["share"] as? NSNumber)?.doubleValue
                ?? Double((item["percent"] as? String ?? "").filter { $0.isNumber || $0 == "." })
            guard let number, number > 0 else { return nil }
            return FeelingShare(feeling: name, share: number)
        }
        return shares.isEmpty ? nil : Array(shares.prefix(4))
    }
}

/// A note's colour bar: one segment per feeling, as tall as its share of the recording.
struct FeelingBar: View {
    let mix: [FeelingShare]
    var fallback: Color = Color(.tertiarySystemFill)
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 1.5) {
                if mix.isEmpty {
                    fallback
                } else {
                    ForEach(mix, id: \.feeling) { part in
                        FeelingColor.color(for: part.feeling)
                            .frame(height: max(3, (geo.size.height - 1.5 * Double(mix.count - 1)) * part.share))
                    }
                }
            }
        }
        .frame(width: 4)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// "tired · nervous · relieved", each word in its own colour, matching the bar.
struct FeelingWords: View {
    let mix: [FeelingShare]
    var separator = " · "
    var showPercent = false
    var body: some View {
        mix.enumerated().reduce(Text("")) { text, item in
            let (index, part) = item
            var word = Text(part.feeling).foregroundColor(FeelingColor.color(for: part.feeling))
            if showPercent { word = word + Text(" \(Int((part.share * 100).rounded()))%").foregroundColor(.secondary) }
            return index == 0 ? word : text + Text(separator).foregroundColor(.secondary) + word
        }
        .accessibilityLabel(mix.map { "\($0.feeling) \(Int(($0.share * 100).rounded())) percent" }.joined(separator: ", "))
    }
}

extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}

/// The same mix laid flat, for a note's page.
struct FeelingStrip: View {
    let mix: [FeelingShare]
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(mix, id: \.feeling) { part in
                    FeelingColor.color(for: part.feeling)
                        .frame(width: max(4, (geo.size.width - 2 * Double(mix.count - 1)) * part.share))
                }
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}
