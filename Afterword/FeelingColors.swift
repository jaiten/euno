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
    /// Each family is one hue. Words within it vary only in lightness, so colour keeps meaning the same thing.
    /// Extra words people and models use, beyond the check-in grid.
    private static let extra: [String: FeelingArea] = [
        "worried": .highUnpleasant, "uneasy": .highUnpleasant, "on edge": .highUnpleasant, "rushed": .highUnpleasant,
        "upset": .highUnpleasant, "uncertain": .highUnpleasant, "unsure": .highUnpleasant, "afraid": .highUnpleasant, "agitated": .highUnpleasant, "conflicted": .highUnpleasant,
        "glad": .highPleasant, "grateful": .lowPleasant, "thankful": .lowPleasant, "connected": .lowPleasant,
        "amused": .highPleasant, "eager": .highPleasant, "curious": .highPleasant, "accomplished": .highPleasant,
        "exhausted": .lowUnpleasant, "sleepy": .lowUnpleasant, "low": .lowUnpleasant, "heavy": .lowUnpleasant,
        "stuck": .lowUnpleasant, "unmotivated": .lowUnpleasant, "regretful": .lowUnpleasant, "nostalgic": .lowPleasant,
        "settled": .lowPleasant, "hopeful": .highPleasant, "at peace": .lowPleasant, "light": .lowPleasant,
    ]

    /// Every known word, looked up in one step: this is asked for every feeling in every row.
    private static let known: [String: FeelingArea] = extra.merging(
        FeelingArea.allCases.flatMap { area in area.words.map { ($0, area) } }.reversed(), uniquingKeysWith: { $1 })

    /// Which kind of feeling a word is, or nil if unknown.
    static func area(of feeling: String) -> FeelingArea? {
        let word = feeling.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let area = known[word] { return area }
        // "a bit anxious", "really tired": match on any known word inside.
        for part in word.split(separator: " ").reversed() {
            if let area = known[String(part)] { return area }
        }
        return nil
    }

    private static func seed(_ word: String) -> UInt32 {
        // A stable number per word (Swift's hashValue changes between launches).
        word.unicodeScalars.reduce(UInt32(2166136261)) { ($0 ^ $1.value) &* 16777619 }
    }

    /// A shade of `base` a little lighter or darker (up to 8%), fixed for each word.
    private static func shade(_ base: Color, word: String, darkenOnly: Bool) -> Color {
        let step = Double(seed(word) % 5) / 4          // 0 … 1
        let delta = darkenOnly ? -0.08 * step : 0.16 * step - 0.08
        let ui = UIColor(base)
        return Color(UIColor { traits in
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ui.resolvedColor(with: traits).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let dark = traits.userInterfaceStyle == .dark
            // In dark mode text gets lighter rather than darker, so it stays readable.
            let d = darkenOnly && dark ? -delta : delta
            return UIColor(hue: h, saturation: s, brightness: min(1, max(0, b + d)), alpha: a)
        })
    }

    private static func normal(_ feeling: String) -> String { feeling.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The fill colour for bars, strips and chips.
    static func color(for feeling: String) -> Color {
        let word = normal(feeling)
        return shade(area(of: word)?.color ?? Theme.Palette.taupe, word: word, darkenOnly: false)
    }

    /// The readable colour for the word itself.
    static func textColor(for feeling: String) -> Color {
        let word = normal(feeling)
        return shade(area(of: word)?.textColor ?? Theme.Palette.taupeText, word: word, darkenOnly: true)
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
    var fallback: Color = Theme.line
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 2) {
                if mix.isEmpty {
                    fallback
                } else {
                    ForEach(mix, id: \.feeling) { part in
                        FeelingColor.color(for: part.feeling)
                            .frame(height: max(3, (geo.size.height - 2 * Double(mix.count - 1)) * part.share))
                    }
                }
            }
        }
        .frame(width: 6)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}

/// "tired · nervous · relieved", each word in its own colour, matching the bar.
struct FeelingWords: View {
    let mix: [FeelingShare]
    var separator = " · "
    var showPercent = false
    var body: some View {
        FeelingWords.text(mix, separator: separator, showPercent: showPercent)
            .accessibilityLabel(mix.map { "\($0.feeling) \(Int(($0.share * 100).rounded())) percent" }.joined(separator: ", "))
    }
    static func text(_ mix: [FeelingShare], separator: String = " · ", showPercent: Bool = false) -> Text {
        mix.enumerated().reduce(Text("")) { text, item in
            let (index, part) = item
            var word = Text(part.feeling).foregroundColor(FeelingColor.textColor(for: part.feeling))
            if showPercent { word = word + Text(" \(Int((part.share * 100).rounded()))%").foregroundColor(Theme.ink2) }
            return index == 0 ? word : text + Text(separator).foregroundColor(Theme.ink3) + word
        }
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
        // Whatever the listed feelings don't cover shows as plain track.
        .background(Theme.line)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}

extension FeelingArea {
    /// The order the four kinds are drawn in everywhere: tense, bright, heavy, settled.
    static func shares(of mix: [FeelingShare]) -> [AreaShare] {
        var totals: [FeelingArea: Double] = [:]
        for part in mix { if let area = FeelingColor.area(of: part.feeling) { totals[area, default: 0] += part.share } }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return FeelingArea.allCases.compactMap { area in totals[area].map { AreaShare(area: area, share: $0 / sum) } }
    }
    /// Several notes' feelings together, each note counting once.
    /// The words that sum a mix up, in step with its bar: the biggest kind of feeling first, each by its strongest word.
    /// (The three biggest words alone could all miss a kind that's spread over many, like calm, content and grateful.)
    static func leading(_ mix: [FeelingShare], count: Int = 3) -> [FeelingShare] {
        let words = mix.sorted { $0.share > $1.share }
        let areas = shares(of: mix).filter { $0.share >= 0.15 }.sorted { $0.share > $1.share }
        var picked = areas.compactMap { area in words.first { FeelingColor.area(of: $0.feeling) == area.area } }
        for word in words where picked.count < count && !picked.contains(word) { picked.append(word) }
        return Array(picked.prefix(count))
    }

    static func shares(of notes: [VoiceNote]) -> [AreaShare] { shares(of: notes.flatMap { $0.insight?.mix ?? [] }) }
}

/// How much of something was one kind of feeling, 0 to 1.
struct AreaShare: Equatable, Identifiable {
    var area: FeelingArea
    var share: Double
    var id: FeelingArea { area }
}

/// A strip in the four check-in colours.
struct AreaStrip: View {
    let shares: [AreaShare]
    var height: CGFloat = 8
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(shares) { part in
                    part.area.color.frame(width: max(4, (geo.size.width - 2 * Double(shares.count - 1)) * part.share))
                }
            }
        }
        .frame(height: height)
        .background(Theme.line)
        .clipShape(RoundedRectangle(cornerRadius: min(4, height / 2)))
        .accessibilityElement()
        .accessibilityLabel(shares.map { "\($0.area.plainName) \(Int(($0.share * 100).rounded())) percent" }.joined(separator: ", "))
    }
}
